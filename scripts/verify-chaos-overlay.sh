#!/usr/bin/env bash
# Contract check of the fault-injection lab and the tracing overlay.
#
# 1. `docker compose config --quiet` for every overlay combination (full and
#    lightweight with chaos and tracing).
# 2. Starts lightweight + docker-compose.chaos.yml with the published images
#    through scripts/chaos, in its own Compose project and on its own host
#    ports, so it runs beside a developer's stack.
# 3. Runs every scenario and asserts an effect a student can observe with curl
#    (a warehouse 503, a slow or failing link, a database health check going
#    DOWN, the feed cursor holding still during a partition, a payment outbox
#    backlog, the backend-to-warehouse link refusing or delaying), then heals
#    and asserts recovery. With backend 3.22.0+ and warehouse-service 1.6.0+
#    (warehouse owns the stock ledger) it also checks that checkout and admin
#    stock adjust answer 503 under warehouse-down while reads and the cart work,
#    and that the stock projection catches up after backend-down warehouse,
#    that an answer lost under warehouse-slow 7000 makes the backend release
#    its reservation at once, that warehouse-slow 7000 plus warehouse-down
#    (the release refused too) leaves an orphaned reservation the reaper
#    releases, and (backend 3.22.2+) that an order save
#    stalled past the reservation timeout still ends with a confirmed
#    reservation (Exercise 9).
# 4. Adds and removes docker-compose.tracing.yml with scripts/tracing and
#    checks that Jaeger answers.
# 5. Tears the stack down with scripts/chaos down.
#
#   scripts/verify-chaos-overlay.sh
#
# Environment: COMPOSE_PROJECT_NAME (default chaos-verify), TOXIPROXY_PORT
# (18474), CHAOS_VERIFY_GATEWAY_PORT (18081), JAEGER_UI_PORT (26686),
# KEEP_RUNNING=true (no teardown), CHAOS_VERIFY_STOCK_LEDGER=auto|true|false
# (auto: on for every backend-rs image, and for the old backend image from tag
# 3.22.0; set true for a local candidate image without a version tag),
# CHAOS_VERIFY_RESERVATION_CLAIMS=auto|true|false (auto: on for backend-rs, and
# from backend 3.22.2). The run shortens the
# warehouse reaper (WAREHOUSE_RESERVATION_CONFIRM_TIMEOUT=PT20S, interval PT5S).
# Needs curl and python3.
set -Eeuo pipefail

cd "$(dirname "$0")/.."
export COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-chaos-verify}"
export TOXIPROXY_PORT="${TOXIPROXY_PORT:-18474}"
export JAEGER_UI_PORT="${JAEGER_UI_PORT:-26686}"
GATEWAY_PORT="${CHAOS_VERIFY_GATEWAY_PORT:-18081}"
# A short reaper, so the orphan and the race checks take seconds, not minutes.
export WAREHOUSE_RESERVATION_CONFIRM_TIMEOUT=PT20S WAREHOUSE_RESERVATION_REAPER_INTERVAL=PT5S
B="http://127.0.0.1:$GATEWAY_PORT"
RUN="cv$(date +%H%M%S)$RANDOM"

work="$(mktemp -d)"
# Own host ports; no docs image build (its local tag is shared with other stacks).
cat > "$work/verify-ports.yml" <<EOF
services:
  gateway:
    ports: !override
      - "127.0.0.1:$GATEWAY_PORT:80"
  ollama-mock:
    ports: !reset []
  postgres:
    ports: !reset []
  docs:
    profiles: ["verify-skip"]
EOF
export CHAOS_EXTRA_FILES="$work/verify-ports.yml"
compose=(docker compose -f lightweight-docker-compose.yml -f docker-compose.chaos.yml -f "$work/verify-ports.yml")

PASS=0; FAIL=0
ok()   { PASS=$((PASS + 1)); printf '  PASS %s\n' "$1"; }
bad()  { FAIL=$((FAIL + 1)); printf '  FAIL %s -- %s\n' "$1" "${2:-}"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "expected '$3', got '$2'"; fi; }
section() { printf '\n== %s\n' "$1"; }
chaos() { scripts/chaos "$@" >/dev/null; }

cleanup() {
  result=$?
  if [[ $result -ne 0 || $FAIL -ne 0 ]]; then
    "${compose[@]}" ps --all || true
    "${compose[@]}" logs --no-color --tail=60 toxiproxy warehouse-service payment-service notification-service delivery-service llm-service || true
  fi
  if [[ "${KEEP_RUNNING:-false}" != "true" ]]; then
    docker compose -p "$COMPOSE_PROJECT_NAME" down --volumes --remove-orphans >/dev/null 2>&1 || true
  fi
  rm -rf "$work"
  exit "$result"
}
trap cleanup EXIT

json() {  # python expression over `d` (parsed stdin)
  python3 -c "import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    d = None
print($1)"
}
J='Content-Type: application/json'
api() {  # METHOD PATH TOKEN [BODY] [extra curl args...] -> $BODY $CODE $TIME
  local out; out="$(mktemp)"
  local args=(-s -o "$out" -w '%{http_code} %{time_total}' -X "$1" "$B$2" -H "$J" -H "X-Request-Id: $RUN-$RANDOM" --max-time 60)
  [ -n "$3" ] && args+=(-H "Authorization: Bearer $3")
  [ -n "${4:-}" ] && args+=(-d "$4")
  [ $# -gt 4 ] && args+=("${@:5}")
  local result; result="$(curl "${args[@]}" || echo "000 0")"
  CODE="${result% *}"; TIME="${result#* }"; BODY="$(cat "$out")"; rm -f "$out"
}
signin() { api POST /api/v1/users/signin "" "{\"username\":\"$1\",\"password\":\"$2\"}"; echo "$BODY" | json 'd["token"]'; }
inside() { "${compose[@]}" exec -T gateway curl "$@"; }  # curl from inside the network
sql() { "${compose[@]}" exec -T postgres psql -U postgres -d testdb -Atc "$1"; }
health() {  # service:port -> HTTP status of /actuator/health
  inside -s -o /dev/null -w '%{http_code}' --max-time "${2:-45}" "http://$1/actuator/health" || true
}
wait_for() {  # seconds command expected
  local got=""; for _ in $(seq 1 "$1"); do got="$(eval "$2" 2>/dev/null || true)"; [ "$got" = "$3" ] && break; sleep 1; done; echo "$got"
}
new_order() {  # token -> order id in $OID
  api GET "/api/v1/products/search?inStock=true&sort=price_asc&size=1" "$1"
  local pid; pid="$(echo "$BODY" | json 'd["content"][0]["id"]')"
  api POST /api/v1/cart/items "$1" "{\"productId\":$pid,\"quantity\":1}"
  api POST /api/v1/orders "$1" '{"street":"Marszalkowska 1","city":"Warszawa","state":"M","zipCode":"00-001","country":"Poland"}'
  OID="$(echo "$BODY" | json 'd["id"]')"
}
pay() {  # token orderId card -> payment id in $PID, status in $PSTATUS
  api POST /api/v1/payments "$1" "{\"orderId\":$2,\"card\":{\"number\":\"$3\",\"expiryMonth\":12,\"expiryYear\":2031,\"cvc\":\"123\",\"holderName\":\"Chaos Tester\"}}" \
    -H "Idempotency-Key: $RUN-$2-$RANDOM"
  [ "$CODE" = 201 ] || bad "payment for order $2" "$CODE $BODY"
  PID="$(echo "$BODY" | json 'd["id"]')"; PSTATUS="$(echo "$BODY" | json 'd["status"]')"
}
order_status() { api GET "/api/v1/orders/$2" "$1"; echo "$BODY" | json 'd["status"]'; }

section "Compose configurations"
for base in docker-compose.yml lightweight-docker-compose.yml; do
  for overlays in "chaos" "tracing" "chaos tracing"; do
    files=(-f "$base")
    for overlay in $overlays; do files+=(-f "docker-compose.$overlay.yml"); done
    if docker compose "${files[@]}" config --quiet; then ok "$base + $overlays"; else bad "$base + $overlays" "config failed"; fi
  done
done
url="$(docker compose -f lightweight-docker-compose.yml -f docker-compose.chaos.yml config --format json \
  | json 'd["services"]["notification-service"]["environment"]["BACKEND_BASE_URL"]')"
check "notification-service goes through toxiproxy:34001" "$url" "http://toxiproxy:34001"
for base in docker-compose.yml lightweight-docker-compose.yml; do
  url="$(docker compose -f "$base" -f docker-compose.chaos.yml config --format json \
    | json 'd["services"]["backend"]["environment"]["WAREHOUSE_URL"]')"
  check "$base: backend reaches warehouse-service through toxiproxy:14005" "$url" "http://toxiproxy:14005"
done
proxy="$(json '[p["listen"] + " -> " + p["upstream"] for p in d if p["name"] == "backend-to-warehouse"]' < chaos/toxiproxy.json)"
check "chaos/toxiproxy.json defines backend-to-warehouse" "$proxy" "['0.0.0.0:14005 -> warehouse-service:4003']"
for base in docker-compose.yml lightweight-docker-compose.yml; do
  wiring="$(docker compose -f "$base" -f docker-compose.chaos.yml config --format json | json '" ".join([
    d["services"]["delivery-service"]["environment"]["BACKEND_BASE_URL"],
    d["services"]["delivery-service"]["environment"]["DATABASE_URL"],
    d["services"]["delivery-service"]["environment"]["BROKER_URL"],
    d["services"]["llm-service"]["environment"]["BACKEND_BASE_URL"]])')"
  check "$base: delivery-service and llm-service go through toxiproxy" "$wiring" \
    "http://toxiproxy:44001 postgres://toxiproxy:55432/testdb amqp://toxiproxy:56161 http://toxiproxy:54001"
done

# Stock-ledger assertions need backend 3.22.0+ (warehouse-service 1.6.0+ owns stock).
backend_image="$("${compose[@]}" config --format json | json 'd["services"]["backend"]["image"]')"
backend_at_least() {  # major minor patch -> true|false from the image tag
  # backend-rs restarted at 1.x and has every behaviour of the Java backend
  # 3.22.2 (stock ledger, reservation claims) since its first release, so any
  # backend-rs image passes; the old `backend` image keeps the version rule.
  printf '%s' "$backend_image" | python3 -c "import re, sys
image = sys.stdin.read()
if re.search(r'(^|/)backend-rs:', image):
    print('true'); sys.exit()
m = re.search(r':(\d+)\.(\d+)\.(\d+)', image)
print('true' if m and tuple(map(int, m.groups())) >= ($1, $2, $3) else 'false')"
}
STOCK_LEDGER="${CHAOS_VERIFY_STOCK_LEDGER:-auto}"
[ "$STOCK_LEDGER" = auto ] && STOCK_LEDGER="$(backend_at_least 3 22 0)"
# The order save and the reaper's lookup wait for each other from backend 3.22.2.
CLAIMS="${CHAOS_VERIFY_RESERVATION_CLAIMS:-auto}"
[ "$CLAIMS" = auto ] && CLAIMS="$(backend_at_least 3 22 2)"
printf '  stock-ledger checks: %s, reservation-claim check: %s (backend %s)\n' "$STOCK_LEDGER" "$CLAIMS" "$backend_image"

section "Start lightweight + chaos ($COMPOSE_PROJECT_NAME, gateway $B, Toxiproxy 127.0.0.1:$TOXIPROXY_PORT)"
"${compose[@]}" pull --ignore-buildable --quiet
up_out="$(scripts/chaos up lightweight)"; printf '%s\n' "$up_out"
printf '%s\n' "$up_out" | grep -qF "App: http://127.0.0.1:$GATEWAY_PORT " \
  && ok "chaos up prints the gateway's real address ($B)" || bad "chaos up app URL" "$(printf '%s\n' "$up_out" | grep 'App:')"
status="$(scripts/chaos status)"
check "status lists the 11 proxies" "$(printf '%s\n' "$status" | grep -cE '^[a-z]+-to-(backend|postgres|warehouse) ')" 11
printf '%s\n' "$status" | grep -q 'No faults active' && ok "no faults after start" || bad "no faults after start" "$status"
for svc in backend warehouse-service payment-service notification-service delivery-service llm-service; do
  env="$(docker inspect "$("${compose[@]}" ps -q "$svc")" --format '{{range .Config.Env}}{{println .}}{{end}}')"
  printf '%s\n' "$env" | grep -qE '^(SPRING_DATASOURCE_URL=jdbc:postgresql://toxiproxy:|BACKEND_BASE_URL=http://toxiproxy:)' \
    && ok "$svc is wired through toxiproxy" || bad "$svc wiring" "$env"
done
env="$(docker inspect "$("${compose[@]}" ps -q backend)" --format '{{range .Config.Env}}{{println .}}{{end}}')"
printf '%s\n' "$env" | grep -qx 'WAREHOUSE_URL=http://toxiproxy:14005' \
  && ok "backend calls warehouse-service through toxiproxy" || bad "backend WAREHOUSE_URL" "$env"

A="$(signin admin 'LocalDemoAdmin123!')"; W="$(signin warehouse warehouse)"
u="cv$RANDOM$RANDOM"
api POST /api/v1/users/signup "" "{\"username\":\"$u\",\"email\":\"$u@example.com\",\"password\":\"Chaos12345!\",\"firstName\":\"Chaos\",\"lastName\":\"Tester\",\"roles\":[\"ROLE_CLIENT\"]}"
T="$(signin "$u" 'Chaos12345!')"
[ -n "$A" ] && [ -n "$W" ] && [ "$T" != None ] && ok "admin, warehouse and a fresh client signed in" || { bad "sign-in" "$BODY"; exit 1; }
api GET /api/v1/warehouse/queue "$W"; check "warehouse queue answers (JWKS cached)" "$CODE" 200

section "backend-down warehouse"
chaos backend-down warehouse
api GET /api/v1/warehouse/queue "$W"
check "warehouse queue -> 503" "$CODE" 503
check "503 says Backend unavailable" "$(echo "$BODY" | json 'd and d.get("message")')" "Backend unavailable"
new_order "$T"; O1="$OID"
check "the backend itself still answers (order created through the direct route)" "$CODE" 201
scripts/chaos status | grep -E '^warehouse-to-backend .*DISABLED' >/dev/null && ok "status shows warehouse-to-backend DISABLED" || bad "status DISABLED"
chaos heal
api GET /api/v1/warehouse/queue "$W"; check "after heal: warehouse queue -> 200" "$CODE" 200

section "backend-slow 2000 warehouse"
chaos backend-slow 2000 warehouse
api GET /api/v1/warehouse/queue "$W"
check "slow queue still 200" "$CODE" 200
python3 -c "import sys; sys.exit(0 if float('$TIME') >= 2.0 else 1)" && ok "queue took ${TIME}s (>= 2 s)" || bad "slow queue" "took ${TIME}s"
chaos heal
api GET /api/v1/warehouse/queue "$W"
python3 -c "import sys; sys.exit(0 if float('$TIME') < 2.0 else 1)" && ok "after heal: queue took ${TIME}s" || bad "healed queue" "took ${TIME}s"

section "backend-flaky 100 warehouse (new TCP connection per request)"
chaos backend-flaky 100 warehouse
failed=0
for _ in 1 2 3 4 5 6 7 8; do
  code="$(inside -s -o /dev/null -w '%{http_code}' --max-time 7 http://toxiproxy:14001/actuator/health || true)"
  [ "$code" = 200 ] || failed=$((failed + 1))
done
[ "$failed" -ge 3 ] && ok "$failed of 8 requests through warehouse-to-backend failed" || bad "flaky" "only $failed of 8 failed"
chaos heal
check "after heal: link answers" "$(inside -s -o /dev/null -w '%{http_code}' --max-time 7 http://toxiproxy:14001/actuator/health || true)" 200

section "bandwidth 8 warehouse"
chaos bandwidth 8 warehouse
speed="$(inside -s -o /dev/null -w '%{speed_download}' --max-time 4 http://toxiproxy:14001/v3/api-docs || true)"
python3 -c "import sys; sys.exit(0 if 0 < float('${speed:-0}') <= 12000 else 1)" && ok "download through the link at ${speed} B/s" || bad "bandwidth" "speed ${speed} B/s"
chaos heal
speed="$(inside -s -o /dev/null -w '%{speed_download}' --max-time 10 http://toxiproxy:14001/v3/api-docs || true)"
python3 -c "import sys; sys.exit(0 if float('${speed:-0}') > 100000 else 1)" && ok "after heal: ${speed} B/s" || bad "bandwidth heal" "speed ${speed} B/s"

section "postgres-down warehouse"
chaos postgres-down warehouse
check "warehouse health -> 503 (database DOWN)" "$(health warehouse-service:4003)" 503
check "payment health unaffected" "$(health payment-service:4004 10)" 200
chaos heal
check "after heal: warehouse health -> 200" "$(wait_for 90 'health warehouse-service:4003 5' 200)" 200

section "postgres-stall warehouse"
chaos postgres-stall warehouse
code="$(health warehouse-service:4003 50)"
[ "$code" != 200 ] && ok "warehouse health not 200 while its database stalls ($code)" || bad "postgres-stall" "health $code"
chaos heal
check "after heal: warehouse health -> 200" "$(wait_for 120 'health warehouse-service:4003 5' 200)" 200

section "warehouse-down / warehouse-slow: the backend-to-warehouse link"
link_health() { inside -s -o /dev/null -w '%{http_code} %{time_total}' --max-time "${1:-10}" http://toxiproxy:14005/actuator/health || true; }
check "link answers before the fault" "$(link_health | cut -d' ' -f1)" 200
chaos warehouse-down
scripts/chaos status | grep -E '^backend-to-warehouse .*DISABLED' >/dev/null && ok "status shows backend-to-warehouse DISABLED" || bad "status DISABLED"
code="$(link_health | cut -d' ' -f1)"
[ "$code" != 200 ] && ok "link refuses while warehouse-down ($code)" || bad "warehouse-down" "link answered $code"
chaos heal
check "after heal: link answers" "$(link_health | cut -d' ' -f1)" 200
chaos warehouse-slow 2000
result="$(link_health)"
python3 -c "import sys; sys.exit(0 if '${result% *}' == '200' and float('${result#* }') >= 2.0 else 1)" \
  && ok "slow link answered after ${result#* }s (>= 2 s)" || bad "warehouse-slow" "$result"
scripts/chaos warehouse-slow 2000 payment >/dev/null 2>&1 && bad "warehouse-slow rejects a target" || ok "warehouse-slow rejects a target"
chaos heal

if [ "$STOCK_LEDGER" = true ]; then
  section "warehouse-down: stock commands answer 503, reads and the cart keep working"
  stock() { api GET "/api/v1/products/$1" "$T"; echo "$BODY" | json 'd and d.get("stockQuantity")'; }
  api GET "/api/v1/products/search?inStock=true&sort=price_asc&size=1" "$T"
  SP="$(echo "$BODY" | json 'd["content"][0]["id"]')"; before="$(stock "$SP")"
  chaos warehouse-down
  api GET "/api/v1/products/$SP" "$T"; check "product read -> 200" "$CODE" 200
  api POST /api/v1/cart/items "$T" "{\"productId\":$SP,\"quantity\":1}"
  case "$CODE" in 2*) ok "cart add -> $CODE" ;; *) bad "cart add" "$CODE $BODY" ;; esac
  api GET /api/v1/cart "$T"; check "cart read -> 200" "$CODE" 200
  api POST /api/v1/orders "$T" '{"street":"Marszalkowska 1","city":"Warszawa","state":"M","zipCode":"00-001","country":"Poland"}'
  check "checkout -> 503" "$CODE" 503
  check "503 says Inventory service unavailable" "$(echo "$BODY" | json 'd and d.get("message")')" "Inventory service unavailable"
  api POST "/api/v1/admin/inventory/$SP/adjustments" "$A" "{\"delta\":1,\"reason\":\"Chaos check\",\"requestId\":\"$(python3 -c 'import uuid; print(uuid.uuid4())')\"}"
  check "admin adjust -> 503" "$CODE" 503
  check "stock unchanged during the outage" "$(stock "$SP")" "$before"
  chaos heal
  api POST /api/v1/orders "$T" '{"street":"Marszalkowska 1","city":"Warszawa","state":"M","zipCode":"00-001","country":"Poland"}'
  check "after heal: checkout of the same cart -> 201" "$CODE" 201
  check "after heal: stock deducted once" "$(stock "$SP")" "$((before - 1))"

  section "backend-down warehouse: stock.outbox.pending grows, the projection catches up"
  pending() { inside -s --max-time 10 http://warehouse-service:4003/actuator/prometheus \
    | awk '/^stock_outbox_pending/ { printf "%d", $2; found=1 } END { if (!found) printf "missing" }'; }
  check "stock_outbox_pending starts at 0" "$(wait_for 30 pending 0)" 0
  api GET /api/v1/admin/suppliers "$A"; SUP="$(echo "$BODY" | json 'd[0]["id"]')"
  api POST /api/v1/admin/purchase-orders "$A" "{\"supplierId\":$SUP,\"lines\":[{\"productId\":$SP,\"quantity\":5,\"unitCost\":1.00}]}"
  PO="$(echo "$BODY" | json 'd["id"]')"
  api POST "/api/v1/admin/purchase-orders/$PO/submit" "$A"; check "purchase order submitted" "$CODE" 200
  before="$(stock "$SP")"
  chaos backend-down warehouse
  api POST "/api/v1/admin/purchase-orders/$PO/receipts" "$A" \
    "{\"requestId\":\"$(python3 -c 'import uuid; print(uuid.uuid4())')\",\"lines\":[{\"productId\":$SP,\"quantity\":5}]}"
  case "$CODE" in 2*) ok "receipt booked in the warehouse ledger without the backend ($CODE)" ;; *) bad "receipt" "$CODE $BODY" ;; esac
  got="$(wait_for 20 "[ \"\$(pending)\" -gt 0 ] 2>/dev/null && echo yes" yes)"
  check "stock_outbox_pending > 0 while the backend is unreachable" "$got" yes
  check "projection still shows the old stock" "$(stock "$SP")" "$before"
  chaos heal
  check "after heal: projection caught up (+5)" "$(wait_for 60 "stock $SP" "$((before + 5))")" "$((before + 5))"
  check "after heal: stock_outbox_pending back to 0" "$(wait_for 30 pending 0)" 0

  # Since backend 3.25.0 (and in every backend-rs) checkout releases a
  # reservation whose reserve call had an unknown outcome at once, so a slow
  # answer alone leaves no orphan. A real orphan needs the release to fail
  # too: cut the link after the reserve reached warehouse-service and before
  # the backend's read timeout fires, then the reaper is the only way back.
  ADDR='{"street":"Marszalkowska 1","city":"Warszawa","state":"M","zipCode":"00-001","country":"Poland"}'
  reservations() { sql "select count(*) from warehouse.stock_reservations where status = '$1'"; }
  last_movement() { sql "select type || ' ' || delta || ' ' || reason from warehouse.stock_movements where product_id = $SP order by id desc limit 1"; }

  section "warehouse-slow 7000: a lost answer, the backend releases the reservation itself"
  api DELETE /api/v1/cart "$T"
  api POST /api/v1/cart/items "$T" "{\"productId\":$SP,\"quantity\":1}"
  before="$(stock "$SP")"; released="$(reservations RELEASED)"; pending="$(reservations PENDING_CONFIRMATION)"
  chaos warehouse-slow 7000
  api POST /api/v1/orders "$T" "$ADDR"
  check "checkout -> 503 at the read timeout" "$CODE" 503
  python3 -c "import sys; sys.exit(0 if 4.5 <= float('$TIME') < 7 else 1)" \
    && ok "503 after ${TIME}s (5 s read timeout, not the 7 s delay)" || bad "503 timing" "${TIME}s"
  check "the backend released the reservation at once" \
    "$(wait_for 10 "reservations RELEASED" "$((released + 1))")" "$((released + 1))"
  check "no reservation left PENDING_CONFIRMATION" "$(reservations PENDING_CONFIRMATION)" "$pending"
  check "stock projection back to $before" "$(wait_for 20 "stock $SP" "$before")" "$before"
  check "last movement is the backend's release" "$(last_movement)" "ORDER_RESTORED 1 Reservation released"
  chaos heal

  section "warehouse-slow 7000 + warehouse-down: the release is lost too, the reaper releases the orphan"
  api DELETE /api/v1/cart "$T"
  api POST /api/v1/cart/items "$T" "{\"productId\":$SP,\"quantity\":1}"
  before="$(stock "$SP")"; released="$(reservations RELEASED)"; pending="$(reservations PENDING_CONFIRMATION)"
  chaos warehouse-slow 7000
  ( api POST /api/v1/orders "$T" "$ADDR"; echo "$CODE" > "$work/orphan-checkout" ) &
  checkout=$!
  # The reserve reaches warehouse-service at once (only its answer waits 7 s):
  # cut the link as soon as the reservation exists, well inside the 5 s timeout.
  got="$(wait_for 5 "reservations PENDING_CONFIRMATION" "$((pending + 1))")"
  chaos warehouse-down
  wait "$checkout" || true
  check "the reservation was booked before the cut" "$got" "$((pending + 1))"
  check "checkout -> 503" "$(cat "$work/orphan-checkout")" 503
  sleep 3  # the backend's release attempt is refused meanwhile
  check "orphan stays PENDING_CONFIRMATION (the release was refused)" "$(reservations PENDING_CONFIRMATION)" "$((pending + 1))"
  check "orphan holds the stock (projection one lower)" "$(wait_for 15 "stock $SP" "$((before - 1))")" "$((before - 1))"
  chaos heal
  check "reaper released it (20 s timeout)" "$(wait_for 60 "reservations RELEASED" "$((released + 1))")" "$((released + 1))"
  check "no reservation left PENDING_CONFIRMATION" "$(reservations PENDING_CONFIRMATION)" "$pending"
  check "stock back to $before" "$(wait_for 20 "stock $SP" "$before")" "$before"
  check "last movement is the reaper's release" "$(last_movement)" "ORDER_RESTORED 1 Reservation expired unconfirmed"
  api DELETE /api/v1/cart "$T"
fi

if [ "$STOCK_LEDGER" = true ] && [ "$CLAIMS" = true ]; then
  section "Exercise 9: an order save stalled past the reservation timeout still confirms"
  api POST /api/v1/cart/items "$T" "{\"productId\":$SP,\"quantity\":1}"
  before="$(stock "$SP")"
  # Hold the customer's cart rows for 30 s: the order save waits, the reaper (20 s) runs meanwhile.
  "${compose[@]}" exec -T postgres psql -U postgres -d testdb -qc \
    "begin; select id from cart_items where username = '$u' for update; select pg_sleep(30); commit;" >/dev/null &
  lock=$!; sleep 1
  since="$(sql "select now()::timestamp - interval '2 seconds'")"
  api POST /api/v1/orders "$T" "$ADDR"
  wait "$lock" || true
  check "checkout -> 201 after the stall" "$CODE" 201
  ORDER="$(echo "$BODY" | json 'd and d.get("id")')"
  check "reservation CONFIRMED for the order, not RELEASED" "$(wait_for 15 "sql \"select status || ' ' || coalesce(order_id::text, '-') from warehouse.stock_reservations where created_at > '$since' order by created_at limit 1\"" "CONFIRMED $ORDER")" "CONFIRMED $ORDER"
  sleep 6  # one more reaper run
  check "stock deducted exactly once" "$(stock "$SP")" "$((before - 1))"
fi

section "postgres-down delivery / backend-down llm"
check "delivery health -> 200" "$(health delivery-service:4006 10)" 200
chaos postgres-down delivery
check "delivery health -> 503 (database DOWN)" "$(wait_for 20 'health delivery-service:4006 10' 503)" 503
check "warehouse health unaffected" "$(health warehouse-service:4003 10)" 200
chaos heal
check "after heal: delivery health -> 200" "$(wait_for 60 'health delivery-service:4006 5' 200)" 200
llm_link() { inside -s -o /dev/null -w '%{http_code}' --max-time 7 http://toxiproxy:54001/actuator/health || true; }
check "llm-to-backend link answers" "$(llm_link)" 200
chaos backend-down llm
code="$(llm_link)"
[ "$code" != 200 ] && ok "llm-to-backend refuses while backend-down llm ($code)" || bad "backend-down llm" "link answered $code"
scripts/chaos postgres-down llm >/dev/null 2>&1 && bad "postgres-down rejects the llm target" || ok "postgres-down rejects the llm target"
chaos heal
check "after heal: llm-to-backend link answers" "$(llm_link)" 200

section "partition-payment"
chaos partition-payment
check "payment health -> 503" "$(health payment-service:4004)" 503
api GET /api/v1/warehouse/queue "$W"; check "warehouse unaffected" "$CODE" 200
chaos heal
check "after heal: payment health -> 200" "$(wait_for 120 'health payment-service:4004 5' 200)" 200

section "partition-warehouse: the feed consumer resumes from its cursor"
pay "$T" "$O1" 4242424242424242
check "card payment captured" "$PSTATUS" CAPTURED
check "order PAID" "$(wait_for 30 "order_status $T $O1" PAID)" PAID
api POST /api/v1/warehouse/shipments "$W" "{\"orderId\":$O1}"; check "shipment released" "$CODE" 201
SID="$(echo "$BODY" | json 'd["id"]')"
cursor_sql="select last_sequence from warehouse.event_cursors where consumer = 'warehouse-service'"
before="$(sql "$cursor_sql")"
chaos partition-warehouse
api POST "/api/v1/orders/$O1/cancel" "$T"; check "customer cancels the order (backend direct route)" "$CODE" 200
sleep 15
check "shipment still AWAITING_PICK during the partition" "$(sql "select status from warehouse.shipments where id = $SID")" AWAITING_PICK
check "cursor did not move during the partition" "$(sql "$cursor_sql")" "$before"
chaos heal
check "after heal: shipment CANCELLED by the feed" \
  "$(wait_for 120 "sql \"select status from warehouse.shipments where id = $SID\"" CANCELLED)" CANCELLED
after="$(sql "$cursor_sql")"
[ "${after:-0}" -gt "${before:-0}" ] && ok "cursor moved $before -> $after" || bad "cursor" "$before -> $after"
check "card refunded by payment-service" \
  "$(wait_for 60 "api GET /api/v1/payments/$PID $T; echo \$BODY | json 'd[\"status\"]'" REFUNDED)" REFUNDED

section "backend-down payment: payment outbox backlog grows and drains"
new_order "$T"; O2="$OID"
pay "$T" "$O2" 4000000000000077
check "async card -> PROCESSING" "$PSTATUS" PROCESSING
chaos backend-down payment
pending_sql="select count(*) from payment.payment_outbox where sent_at is null"
pending="$(wait_for 40 "[ \"\$(sql \"$pending_sql\")\" -gt 0 ] && echo yes" yes)"
check "payment result waits in payment_outbox" "$pending" yes
check "order still PENDING" "$(order_status "$T" "$O2")" PENDING
chaos heal
check "after heal: order PAID" "$(wait_for 90 "order_status $T $O2" PAID)" PAID
check "after heal: payment_outbox drained" "$(wait_for 30 "sql \"$pending_sql\"" 0)" 0

section "backend-down payment + cancel: late payment result -> 409 -> VOIDED"
new_order "$T"; O3="$OID"
pay "$T" "$O3" 4000000000000077; P3="$PID"
check "async card -> PROCESSING" "$PSTATUS" PROCESSING
chaos backend-down payment
check "payment result waits in payment_outbox" \
  "$(wait_for 40 "sql \"select count(*) from payment.payment_outbox where order_id = $O3 and sent_at is null\"" 1)" 1
api POST "/api/v1/orders/$O3/cancel" "$T"; check "customer cancels the order meanwhile" "$CODE" 200
chaos heal
check "after heal: payment VOIDED" \
  "$(wait_for 90 "api GET /api/v1/payments/$P3 $T; echo \$BODY | json 'd[\"status\"]'" VOIDED)" VOIDED
check "outbox recorded the 409" "$(sql "select last_error from payment.payment_outbox where order_id = $O3")" "409 Order is not payable"
check "order stays CANCELLED" "$(order_status "$T" "$O3")" CANCELLED

section "Tracing overlay on top of the lab"
scripts/tracing up lightweight >/dev/null
check "Jaeger UI answers" "$(wait_for 60 "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$JAEGER_UI_PORT/" 200)" 200
check "Jaeger query API answers" "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$JAEGER_UI_PORT/api/v3/services")" 200
env="$(docker inspect "$("${compose[@]}" ps -q backend)" --format '{{range .Config.Env}}{{println .}}{{end}}')"
printf '%s\n' "$env" | grep -qx 'TRACING_ENABLED=true' && printf '%s\n' "$env" | grep -q '^SPRING_DATASOURCE_URL=jdbc:postgresql://toxiproxy:' \
  && ok "backend has tracing on and still goes through toxiproxy" || bad "backend env" "$env"
check "backend healthy again" "$(wait_for 180 "docker inspect --format '{{.State.Health.Status}}' \$(${compose[*]} ps -q backend)" healthy)" healthy
scripts/tracing down lightweight >/dev/null
check "Jaeger removed" "$(docker ps -q --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME" --filter label=com.docker.compose.service=jaeger | wc -l | tr -d ' ')" 0
check "lab still running" "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$TOXIPROXY_PORT/version")" 200

section "Tear down"
if [[ "${KEEP_RUNNING:-false}" != "true" ]]; then
  scripts/chaos down >/dev/null 2>&1
  check "scripts/chaos down removed the stack" \
    "$(docker ps -aq --filter "label=com.docker.compose.project=$COMPOSE_PROJECT_NAME" | wc -l | tr -d ' ')" 0
fi

printf '\nResult: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
