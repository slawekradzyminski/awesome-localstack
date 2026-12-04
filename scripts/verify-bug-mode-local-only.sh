#!/usr/bin/env bash
# Bug mode (docs-site/docs/reference/BUG_MODE_PLAN.md) plants training defects behind APP_BUG_MODE. It must never
# reach production or the l20 compatibility gate.
#
# Static (no Docker beyond `docker compose config`):
#   - production never mentions APP_BUG_MODE, the overlay or TRAINER_PAGES (the server Compose
#     file, Ansible, the gateway and edge configuration), nor does the compatibility stack,
#   - the main local profiles do not set them either: bug mode comes only with the overlay,
#   - every application service of docker-compose.server.yml carries APP_DEPLOYMENT=production,
#     the marker each service refuses bug mode with,
#   - the overlay sets only APP_BUG_MODE=true on the application services (plus the trainer
#     wiki build), publishes no port and pins no other image.
#
# --live also runs the pinned images of the lightweight profile:
#   - every application service, configured as the bug-mode stack would configure it but with
#     APP_DEPLOYMENT=production, exits non-zero with the guard message,
#   - the frontend serves /config.js with mode "training" in bug mode and null without it.
#
#   bash scripts/verify-bug-mode-local-only.sh          # static checks
#   bash scripts/verify-bug-mode-local-only.sh --live   # static checks and the image checks
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

overlay=docker-compose.bugs.yml
apps=(backend warehouse-service payment-service notification-service delivery-service llm-service frontend)
guard_message='APP_BUG_MODE must be off in production'

# Production and the l20 gate never mention bug mode.
forbidden='APP_BUG_MODE|docker-compose\.bugs|TRAINER_PAGES'
production=(docker-compose.server.yml docker-compose.compatibility.yml ansible nginx)
if hits=$(grep -rnE "$forbidden" "${production[@]}" 2>/dev/null); then
  fail "bug mode appears in production or compatibility configuration:"$'\n'"$hits"
fi

# The main local profiles start without it; it comes only with the overlay.
for profile in docker-compose.yml lightweight-docker-compose.yml; do
  if hits=$(grep -nE "$forbidden" "$profile"); then
    fail "$profile mentions bug mode; it belongs only in $overlay:"$'\n'"$hits"
  fi
done

# Every application service in production carries the marker.
python3 - <<'PY' <(docker compose -f docker-compose.server.yml config --format json) || failures=$((failures + 1))
import json, sys
services = json.load(open(sys.argv[1]))["services"]
apps = ("backend", "warehouse-service", "payment-service", "notification-service",
        "delivery-service", "llm-service", "frontend")
names = [n for n in services if n in apps or n.removeprefix("aitesters-") in apps]
missing = [n for n in names if (services[n].get("environment") or {}).get("APP_DEPLOYMENT") != "production"]
if len(names) < 2 * len(apps):
    print(f"FAIL: expected awesome and aitesters application services, found {sorted(names)}", file=sys.stderr)
    sys.exit(1)
if missing:
    print(f"FAIL: docker-compose.server.yml lacks APP_DEPLOYMENT=production on {missing}", file=sys.stderr)
    sys.exit(1)
PY

# The overlay: only the switch on the application services, and the trainer wiki build.
if [[ ! -f "$overlay" ]]; then
  fail "$overlay is missing"
else
  for profile in lightweight-docker-compose.yml docker-compose.yml; do
    python3 - "$profile" "$overlay" <<'PY' \
      <(docker compose -f "$profile" config --format json) \
      <(docker compose -f "$profile" -f "$overlay" config --format json) || failures=$((failures + 1))
import json, sys
profile, overlay, base_file, merged_file = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
base, merged = json.load(open(base_file))["services"], json.load(open(merged_file))["services"]
apps = {"backend", "warehouse-service", "payment-service", "notification-service",
        "delivery-service", "llm-service", "frontend"}
problems = []
if set(base) != set(merged):
    problems.append(f"adds or removes services: {sorted(set(base) ^ set(merged))}")
for name in sorted(set(base) & set(merged)):
    before, after = dict(base[name]), dict(merged[name])
    env_before = dict(before.pop("environment", None) or {})
    env_after = dict(after.pop("environment", None) or {})
    if name in apps:
        if env_after.pop("APP_BUG_MODE", None) != "true":
            problems.append(f"{name}: APP_BUG_MODE is not \"true\"")
    elif name == "docs":
        if after.get("image") != "awesome-localstack/docs:bugs":
            problems.append("docs: the trainer build needs its own tag awesome-localstack/docs:bugs")
        if (after.get("build") or {}).get("args", {}).get("TRAINER_PAGES") != "true":
            problems.append("docs: TRAINER_PAGES must be \"true\"")
        for key in ("image", "build"):
            before.pop(key, None)
            after.pop(key, None)
    if env_before != env_after:
        problems.append(f"{name}: changes environment beyond APP_BUG_MODE")
    if before != after:
        changed = sorted(k for k in set(before) | set(after) if before.get(k) != after.get(k))
        problems.append(f"{name}: changes {changed}")
for problem in problems:
    print(f"FAIL: {overlay} on {profile}: {problem}", file=sys.stderr)
sys.exit(1 if problems else 0)
PY
  done
fi

if [[ "${1:-}" == --live ]]; then
  merged=$(docker compose -f lightweight-docker-compose.yml -f "$overlay" config --format json)
  service() { python3 -c 'import json, sys; print(json.dumps(json.loads(sys.argv[1])["services"][sys.argv[2]]))' "$merged" "$1"; }

  for app in "${apps[@]}"; do
    spec=$(service "$app")
    image=$(python3 -c 'import json, sys; print(json.loads(sys.argv[1])["image"])' "$spec")
    # The bug-mode configuration of the stack, marked as production: no network, so the
    # service has nothing to reach; the guard must stop it before it tries.
    env_args=()
    while IFS= read -r -d '' pair; do env_args+=(-e "$pair"); done < <(python3 -c '
import json, sys
env = dict(json.loads(sys.argv[1]).get("environment") or {})
env["APP_DEPLOYMENT"] = "production"
sys.stdout.write("".join(k + "=" + str(v or str()) + chr(0) for k, v in env.items()))' "$spec")
    # At most 60 s: a service that ignores the guard keeps running. `timeout` is GNU only, so
    # macOS falls back to perl's alarm (exit 142); the container is removed by name either way.
    name="bug-mode-guard-$app-$$"
    limit=(timeout 60)
    command -v timeout >/dev/null || limit=(perl -e 'alarm shift; exec @ARGV' 60)
    set +e
    output=$("${limit[@]}" docker run --rm --name "$name" --network none ${env_args[@]+"${env_args[@]}"} "$image" 2>&1)
    status=$?
    set -e
    docker rm -f "$name" >/dev/null 2>&1 || true
    if [[ $status -eq 0 || $status -eq 124 || $status -eq 142 ]]; then
      fail "$app ($image) did not refuse bug mode in production (exit $status)"
    elif ! grep -q "$guard_message" <<<"$output"; then
      fail "$app ($image) exited $status without the guard message:"$'\n'"$(tail -5 <<<"$output")"
    else
      echo "ok: $app refuses bug mode in production"
    fi
  done

  frontend_image=$(python3 -c 'import json, sys; print(json.loads(sys.argv[1])["image"])' "$(service frontend)")
  for mode in on off; do
    env_args=()
    [[ $mode == on ]] && env_args=(-e APP_BUG_MODE=true)
    id=$(docker run -d ${env_args[@]+"${env_args[@]}"} "$frontend_image")
    config=""
    for _ in $(seq 1 20); do
      config=$(docker exec "$id" cat /usr/share/nginx/html/config.js 2>/dev/null || true)
      [[ -n $config ]] && break
      sleep 0.5
    done
    docker rm -f "$id" >/dev/null
    expected='mode: null'
    [[ $mode == on ]] && expected='mode: "training"'
    if [[ $config != *"$expected"* ]]; then
      fail "frontend with bug mode $mode serves config.js \"$config\", expected $expected"
    else
      echo "ok: frontend config.js with bug mode $mode"
    fi
  done
fi

if [[ $failures -gt 0 ]]; then
  echo "$failures bug mode check(s) failed" >&2
  exit 1
fi
echo "bug mode is local only: absent from production and the l20 gate, opt-in through $overlay"
