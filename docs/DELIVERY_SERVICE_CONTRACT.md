# Delivery service contract

`delivery-service` is the last-mile courier of the shop: every paid order gets a
delivery, a simulated courier moves it to the customer's door (or back to the
sender), and its tracking UI is the stack's first **micro-frontend**. It is an
independent product: it reads the shop's commerce events, never writes to the
backend or warehouse-service, and ships its own UI.

| Item | Value |
| --- | --- |
| Repository | [slawekradzyminski/delivery-service-rs](https://github.com/slawekradzyminski/delivery-service-rs) |
| Stack | Rust (axum, sqlx, fe2o3-amqp); micro-frontend in TypeScript + Lit |
| Image | `slawekradzyminski/delivery-service-rs` (distroless, amd64 + arm64), about 10 MiB RSS |
| Port | 4006 (never published on the host) |
| Database | Schema and role `delivery` in the backend's database (`testdb`, `aitesters` on the sandbox) |
| Healthcheck | `["CMD", "/delivery-service-rs", "healthcheck"]` |
| Memory | `mem_limit: 64m` in every profile |
| OpenAPI | `/delivery/v3/api-docs` through the gateway ("Delivery service") |
| Micro-frontend | `/mfe/delivery/remote.js` through the gateway |

## How it relates to warehouse-service

warehouse-service already simulates a carrier for its shipments and moves the
order to `DELIVERED` (see the [tracking addendum](WAREHOUSE_SERVICE_CONTRACT.md#addendum-shipment-tracking-warehouse-service-120)).
That stays the order's record. delivery-service keeps its own delivery next to
it and never changes the order or sends customer emails:

- failed attempts and returns are delivery-service facts only (the order stays `SHIPPED`);
- the shop's `shipment.delivered` closes an open delivery as `DELIVERED`;
- when the courier is already returning the parcel, the delivery keeps its state
  and is flagged `discrepancy = true`: two systems that disagree, a deliberate
  exercise in eventual consistency.

## State machine

```text
            order.paid                    shipment.shipped (handover)
  (none) ─────────────▶ BOOKED ───────────────────────────▶ PACKED
                          │ order.cancelled                    │ courier step
                          ▼                                    ▼
                      CANCELLED                            IN_TRANSIT
                                                               │ courier step
                                                               ▼
                                     ┌──────────────── OUT_FOR_DELIVERY ◀───────┐
                         success     │                         │ failure        │ step (attempt < max)
                                     ▼                         ▼                │
                                 DELIVERED ◀── shipment.delivered ── FAILED_ATTEMPT
                                                               │ step (attempt = max)
                                                               ▼
                                                          RETURNING ──step──▶ RETURNED
```

Every order that reaches `PAID` already holds a confirmed stock reservation
(reserve and confirm happen at checkout), so `order.paid` is the booking trigger.
The courier starts at the handover. Each step takes `DELIVERY_COURIER_STEP_INTERVAL`
(`PT15S` locally, `PT1M` on the server). A doorstep attempt fails with probability
`DELIVERY_COURIER_FAILURE_RATE` (0.2), decided by a hash of the order id, the
attempt and `DELIVERY_COURIER_SEED`, so one order always tells the same story.
After `DELIVERY_COURIER_MAX_ATTEMPTS` (2) failed attempts the parcel goes back.

## Events consumed

No producer changes. The service reads the existing events:

| Event | Effect |
| --- | --- |
| `order.paid` | Book (`BOOKED`), destination city from the order snapshot when the backend allows it |
| `shipment.shipped` | `BOOKED → PACKED` (books first when `order.paid` was never seen) |
| `order.cancelled` | `BOOKED → CANCELLED`; later states are left alone |
| `shipment.delivered` | Close as `DELIVERED`, or flag a returning delivery |

- **Broker** (full and server profiles, lightweight + `docker-compose.broker.yml`):
  queue `<site>.commerce.events.delivery-service` with the filter
  `type IN ('order.paid','order.cancelled','shipment.shipped','shipment.delivered')`
  and its own `DLQ.<site>.commerce.events.delivery-service`
  ([topology](EVENT_BROKER_CONTRACT.md#broker-topology)). AMQP 1.0 on the default
  acceptor, like the other Rust consumers.
- **Feed** (lightweight profile): `GET /internal/v1/events` every 5 s with its cursor.
- Each event is applied in one transaction with its id in `processed_events`.
  Events older than `EVENTS_MAX_AGE` (24 h) are recorded without effect.
- `scripts/broker stat|dlq|redrive|purge-dlq delivery` work as for the other
  services; there is no `poison delivery`, because every type its queue accepts
  also reaches notification-service.

## Public API

| Method and path | Access |
| --- | --- |
| `GET /api/v1/deliveries?status=&username=&page=&size=` | own deliveries; `ROLE_ADMIN` and `ROLE_WAREHOUSE`: all |
| `GET /api/v1/deliveries/{id}` | owner, admin, warehouse |
| `GET /api/v1/orders/{orderId}/delivery` | owner, admin, warehouse |
| `GET /api/v1/deliveries/track/{trackingCode}` | public; without order, user and address |
| `POST /api/v1/deliveries/{id}/courier/advance` | owner, admin, warehouse: one step now |
| `PUT /api/v1/deliveries/{id}/courier/script` `{"attempts":["FAIL","DELIVER"]}` | owner, admin: outcome of the next attempts |
| `PUT /api/v1/deliveries/{id}/courier/paused` `{"paused":true}` | owner, admin: freeze this delivery |
| `GET /api/v1/admin/deliveries/courier` | admin: the courier settings in effect |

The test controls work per delivery, so on the shared production sites nobody
changes everyone's courier. Errors are `{"message": ...}`; tokens are the
backend's RS256 JWTs, verified with `/internal/v1/jwks.json` like the other services.

## Micro-frontend

delivery-service serves two custom elements in one ES module at
`/mfe/delivery/remote.js`: `<awesome-delivery-tracking order-id="…">` and
`<awesome-delivery-list>`. The frontend loads it at run time on
`/orders/:id/delivery` and `/deliveries` through a generic `RemoteElement`
loader; nothing of it is in the frontend build. Contract: properties
`apiBaseUrl` and `getAccessToken`, events `delivery:unauthorized` (the shell
refreshes the session and calls `reload()`) and `delivery:navigate`. The
elements render in an open shadow root with `delivery-*` test ids. When the
module cannot be loaded, the page shows a notice and the rest of the app works.

## Backend changes

Additive changes the backend needs (not in backend-rs 1.0.3):

| # | Change | Why |
| --- | --- | --- |
| B1 | Internal caller `Delivery` with `DELIVERY_SERVICE_TOKEN`, accepted on `/internal/v1/jwks.json`, `/internal/v1/events` and `GET /internal/v1/orders/{id}` | Token verification, the feed transport and the destination city |
| B2 | Swagger UI definition "Delivery service" → `/delivery/v3/api-docs` | The Swagger dropdown |

Until B1 ships, delivery-service still books, ships and cancels deliveries from
the broker (the broker needs no token), but every authenticated API call answers
503 "Backend unavailable" because the JWKS request is refused, and the
lightweight profile's feed answers 401. Both Compose profiles already pass
`DELIVERY_SERVICE_TOKEN` to the backend, which ignores it until B1.

## Deployment

- Compose: `delivery-service` in the lightweight, full and server profiles, and
  `aitesters-delivery-service` on the server, after the one-shot
  `postgres-roles` service (role `delivery`, `DELIVERY_DB_PASSWORD`).
- Gateway: `/api/v1/deliveries`, `/api/v1/deliveries/`, `/api/v1/admin/deliveries/`,
  `~ ^/api/v1/orders/\d+/delivery$`, `^~ /delivery/v3/api-docs` and
  `^~ /mfe/delivery/` in every application server block, with a variable upstream.
- Vault: `delivery_service_token`, `aitesters_delivery_service_token`,
  `delivery_postgres_password`, `aitesters_delivery_postgres_password`
  (`.env.delivery`, `.env.aitesters-delivery`). The deploy refuses to start
  without them and without a published image digest.
- The aitesters nightly reset recreates `aitesters-delivery-service` with its database.
- The deploy's verify role checks the direct and public routes and the role isolation.
