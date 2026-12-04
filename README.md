# Awesome LocalStack

Docker orchestration for the training stack built from separate backend,
frontend, warehouse-service, payment-service, notification-service,
delivery-service, llm-service, JMS consumer and model-mock repositories. Every
application service except the frontend is a Rust binary; only the
infrastructure (PostgreSQL, ActiveMQ Artemis, Mailpit, nginx) comes from
upstream images.

This README is organized by the three main profiles:

- lightweight
- full
- server

For the detailed published-port matrix, see [docs-site/docs/reference/PROFILE_URLS.md](docs-site/docs/reference/PROFILE_URLS.md).

Every profile also serves a browsable documentation wiki (architecture,
business flows, operations, test ideas) at `/docs/`, for example
`http://localhost:8081/docs/` or `https://awesome.byst.re/docs/`. Its sources
are in [docs-site/docs/](docs-site/docs/); the detailed contracts, runbooks and
release history are its Reference section, [docs-site/docs/reference/](docs-site/docs/reference/).

For classroom or workshop use focused on the lightweight stack, see [docs-site/docs/reference/STUDENT_GUIDE.md](docs-site/docs/reference/STUDENT_GUIDE.md).

SSO, the mocked Google/GitHub social login and Keycloak (port `8082`) were removed from every profile on 2026-11-12 (backend 3.18.0 and frontend 3.13.0 have no SSO code). Sign in with the application password users below.

For repository-owned image publishing and the first-party compatibility set
(nine published images), see [docs-site/docs/reference/CONTAINER_RELEASES.md](docs-site/docs/reference/CONTAINER_RELEASES.md).

For the coupon, review, wishlist, CSV, idempotent checkout and conditional
update training features, see
[docs-site/docs/reference/COMMERCE_FULFILMENT.md](docs-site/docs/reference/COMMERCE_FULFILMENT.md). Warehouse
fulfilment, returns and purchasing are served by `warehouse-service`; its API
boundary (including shipment tracking) is documented in
[docs-site/docs/reference/WAREHOUSE_SERVICE_CONTRACT.md](docs-site/docs/reference/WAREHOUSE_SERVICE_CONTRACT.md). Card
payments with simulated test cards are served by `payment-service`; see
[docs-site/docs/reference/PAYMENT_SERVICE_CONTRACT.md](docs-site/docs/reference/PAYMENT_SERVICE_CONTRACT.md) and, for the
signed payment notifications and user webhooks, [docs-site/docs/reference/WEBHOOKS.md](docs-site/docs/reference/WEBHOOKS.md).
User webhooks and the customer's commerce emails are served by
`notification-service`; see
[docs-site/docs/reference/NOTIFICATION_SERVICE_CONTRACT.md](docs-site/docs/reference/NOTIFICATION_SERVICE_CONTRACT.md).
The Ollama chat, generate and tool-calling API (`/api/v1/ollama/*`) is served by
`llm-service`, split out of the backend with no visible change; see
[docs-site/docs/reference/LLM_SERVICE_CONTRACT.md](docs-site/docs/reference/LLM_SERVICE_CONTRACT.md).
Last-mile courier deliveries (`/api/v1/deliveries*`) and the delivery tracking
micro-frontend (web components at `/mfe/delivery/remote.js`, mounted by the
frontend on `/orders/:id/delivery` and `/deliveries`) are served by
`delivery-service`; see
[docs-site/docs/reference/DELIVERY_SERVICE_CONTRACT.md](docs-site/docs/reference/DELIVERY_SERVICE_CONTRACT.md).
The distributed-systems lab (stock reservations with a time limit, split
shipments from several warehouses, fault injection and tracing) is described in
[docs-site/docs/reference/DISTRIBUTED_LAB_CONTRACTS.md](docs-site/docs/reference/DISTRIBUTED_LAB_CONTRACTS.md).

Each main compose file now has its own fixed Compose project name. That means switching between `lightweight`, `full`, and `server` should no longer produce normal orphan warnings just because the profiles define different services.

This does not mean the profiles can run side by side on the same machine. `lightweight` and `full` still publish overlapping host ports such as `8081` and `11434`, so stop one profile before starting the other.

## Lightweight Profile

Use this most of the time for local work.

It uses the same immutable backend, frontend, and model-mock releases as the
reviewed server compatibility set. The backend, `warehouse-service`,
`payment-service`, `notification-service`, `delivery-service`, `llm-service`
and the Ollama mock are Rust services. The
backend (`local` profile), warehouse-service, payment-service,
notification-service (`docker,demo`) and delivery-service share one small tmpfs
PostgreSQL (schemas `warehouse`, `payment`, `notification` and `delivery`, each
with its own role), so data resets whenever the stack is recreated.
llm-service has no database; it reaches the backend's internal API. Commerce emails stay in
notification-service's local outbox (`/api/v1/local/notifications/outbox`).
The services exchange commerce events through the backend's HTTP feed; add
`-f docker-compose.broker.yml` to carry them through ActiveMQ Artemis instead
(see [Event broker transport](#event-broker-transport)).

Start it with:

```bash
docker compose -f lightweight-docker-compose.yml up -d
```

Main app URL:

- `http://localhost:8081/login`

Other useful lightweight URLs:

- Swagger UI: `http://localhost:8081/swagger-ui/index.html` (definitions: "Backend", "Payment service", "Warehouse service", "Notification service" and "Delivery service")
- OpenAPI JSON: `http://localhost:8081/v3/api-docs`
- warehouse-service OpenAPI JSON: `http://localhost:8081/warehouse/v3/api-docs`
- payment-service OpenAPI JSON: `http://localhost:8081/payment/v3/api-docs`
- notification-service OpenAPI JSON: `http://localhost:8081/notification/v3/api-docs`
- delivery-service OpenAPI JSON: `http://localhost:8081/delivery/v3/api-docs`
- commerce email log of the signed-in user: `http://localhost:8081/api/v1/notifications/emails`
- public parcel tracking: `http://localhost:8081/api/v1/tracking/{trackingNumber}`
- courier delivery of an order: `http://localhost:8081/orders/{id}/delivery` (page), `http://localhost:8081/api/v1/orders/{id}/delivery` (API)
- image through gateway: `http://localhost:8081/images/iphone.png`
- mocked LLM generate endpoint: `http://localhost:11434/api/generate`

Database for manual testers ([STUDENT_GUIDE.md](docs-site/docs/reference/STUDENT_GUIDE.md#look-into-the-database)):

- pgweb, a read-only database UI in the browser: `http://localhost:8081/db/`
- database clients (DBeaver, DataGrip, psql): `127.0.0.1:15432`, database `testdb`,
  `tester` / `tester` (read-only) or `postgres` / `postgres` (`DB_HOST_PORT` moves the port)
- client setup, table diagrams and sample queries: the wiki's
  [Database for testers](docs-site/docs/testers/database.md)

Password-login demo users:

- `admin` / `LocalDemoAdmin123!`
- `client` / `client`
- `client2` / `client2`
- `client3` / `client3`
- `warehouse` / `warehouse` (warehouse role)

Architecture:

```mermaid
flowchart LR
    U[Browser]
    G[Gateway<br/>localhost:8081<br/>serves frontend + /images]
    F[Frontend]
    B[Backend]
    W[Warehouse Service<br/>internal 4003, PostgreSQL]
    PS[Payment Service<br/>internal 4004, PostgreSQL]
    NS[Notification Service<br/>internal 4005, PostgreSQL]
    DS[Delivery Service<br/>internal 4006, PostgreSQL]
    L[LLM Service<br/>internal 4007]
    O[Ollama Mock<br/>localhost:11434]

    U --> G
    G --> F
    G --> B
    G -->|warehouse + tracking paths| W
    G -->|payment paths| PS
    G -->|webhook + notification paths| NS
    G -->|delivery paths + /mfe/delivery/| DS
    G -->|four Ollama paths| L
    W -->|/internal/v1| B
    PS -->|/internal/v1 + event feed| B
    NS -->|event feed| B
    DS -->|event feed| B
    L -->|/internal/v1| B
    L --> O
```

What students should verify:

```bash
docker compose -f lightweight-docker-compose.yml ps -a
curl -i http://localhost:8081/login
curl -i http://localhost:8081/v3/api-docs
curl -i http://localhost:8081/warehouse/v3/api-docs
curl -i http://localhost:8081/payment/v3/api-docs
curl -i http://localhost:8081/notification/v3/api-docs
curl -i http://localhost:8081/delivery/v3/api-docs
curl -i http://localhost:8081/images/iphone.png
curl -i -X POST http://localhost:11434/api/generate \
  -H 'Content-Type: application/json' \
  -d '{"model":"qwen3.5:2b","prompt":"hello"}'
```

Expected:

- long-running containers are `Up`; the one-shots `postgres-roles` and `db-tester-role` show `Exited (0)`
- login page loads
- Swagger and the five OpenAPI documents (backend, warehouse, payment, notification and delivery) respond with `200`
- product image responds with `200`
- the mocked model path responds with the same `qwen3.5:2b` default used across the migration
- mocked LLM generate endpoint responds with `200`

Useful logs:

```bash
docker compose -f lightweight-docker-compose.yml logs -f backend warehouse-service payment-service notification-service delivery-service llm-service gateway
docker compose -f lightweight-docker-compose.yml logs -f ollama-mock
```

Stop it with:

```bash
docker compose -f lightweight-docker-compose.yml down
```

## Full Profile

Use this when you want the local app plus DB, queueing, email testing,
consumer, and a real GPU-accelerated local model. Commerce events travel
through ActiveMQ Artemis here (`EVENTS_TRANSPORT=broker`; set
`EVENTS_TRANSPORT=feed` before `docker compose up` to compare with the HTTP
feed).

Start it with:

```bash
docker compose up -d
```

The full profile uses the isolated Compose project name `awesome-full-native`.
This prevents an older checkout that still defines the legacy containerized
Ollama stack (`awesome-full`) from silently replacing the native runtime. The
backend transport is fixed to the Docker Model Runner adapter, while the model
itself remains selectable with `OLLAMA_MODEL` or the model field in the UI.

For a clean, verified startup that also removes obsolete services, use:

```bash
./run-docker-compose.sh
```

The Artemis `2.55.0` image uses the
explicit `activemq-data` volume; do not attach an anonymous instance volume
created by the retired `apache/activemq-artemis` image. Drain or export pending
messages before the first broker upgrade.

This local full stack intentionally starts the backend with `docker,demo`, so PostgreSQL-backed demo users, products, and sample orders are available with the same seeded admin credentials as the lightweight profile.

`warehouse-service`, `payment-service`, `notification-service` and
`delivery-service` run against the same PostgreSQL database in the
`warehouse`, `payment`, `notification` and `delivery` schemas (each with its
own role, prepared by the one-shot `postgres-roles`).
notification-service sends commerce emails
through ActiveMQ and the consumer to Mailpit, like the backend's own emails.

Main app URL:

- `http://localhost:8081/login`

Other useful full-profile URLs:

- Swagger UI: `http://localhost:8081/swagger-ui/index.html` (definitions: "Backend", "Payment service", "Warehouse service", "Notification service" and "Delivery service")
- OpenAPI JSON: `http://localhost:8081/v3/api-docs`
- warehouse-service OpenAPI JSON: `http://localhost:8081/warehouse/v3/api-docs`
- payment-service OpenAPI JSON: `http://localhost:8081/payment/v3/api-docs`
- notification-service OpenAPI JSON: `http://localhost:8081/notification/v3/api-docs`
- delivery-service OpenAPI JSON: `http://localhost:8081/delivery/v3/api-docs`
- commerce email log of the signed-in user: `http://localhost:8081/api/v1/notifications/emails`
- public parcel tracking: `http://localhost:8081/api/v1/tracking/{trackingNumber}`
- Toxiproxy API (fault-injection lab): `http://127.0.0.1:8474`
- Jaeger UI (tracing overlay): `http://127.0.0.1:16686`
- ActiveMQ console: `http://localhost:8161`
- Mailpit UI: `http://localhost:8025/`
- consumer metrics: `http://localhost:4002/actuator/prometheus`
- Docker Model Runner status: `docker model status`
- Postgres: `localhost:5432`
- pgweb (read-only database UI): `http://localhost:8081/db/`

If you need to refresh seeded PostgreSQL demo data after fixture or credential changes:

```bash
docker compose down -v
docker compose up -d
```

The full profile declares Bonsai directly as a Compose model:

```text
hf.co/prism-ml/Bonsai-27B-gguf:Q1_0
```

Docker Desktop Model Runner downloads the GGUF once, caches it outside the
application containers, and serves its Ollama-compatible API with the Metal
llama.cpp backend on Apple Silicon. This avoids the large custom Ollama image
and keeps normal startup to one command.

Compose also builds a small, model-neutral `ollama-dmr-adapter` image locally.
It normalizes the wire-format differences needed by the current backend:
null JSON-Schema members and streamed/stringified tool arguments. The adapter
does not contain the model; its local image is about 17 MB, while Docker Model
Runner owns the cached GGUF.

Enable Model Runner once on a new Mac:

```bash
docker desktop enable model-runner
docker model status
```

Then normal startup is always:

```bash
docker compose up -d
```

To use a different Docker Model Runner or Hugging Face GGUF artifact, override
`OLLAMA_MODEL` without editing Compose:

```bash
OLLAMA_MODEL=hf.co/unsloth/Qwen3.5-2B-GGUF:Q4_K_M docker compose up -d
```

The model name sent from the frontend must match the selected artifact. The
frontend model field remains user-editable, so it can be changed at runtime.

Verify the actual Compose path (llm-service -> adapter -> Docker Model Runner):

```bash
docker compose exec -T llm-service printenv OLLAMA_BASE_URL
docker run --rm --network awesome-full-native_my-private-ntwk \
  curlimages/curl:8.21.0@sha256:7c12af72ceb38b7432ab85e1a265cff6ae58e06f95539d539b654f2cfa64bb13 \
  http://ollama-dmr-adapter:11434/api/tags
docker model ps
```

Docker Model Runner models are not containers, so Bonsai appears in
`docker model ps`, not `docker compose ps`. Models are loaded lazily on the
first inference request.

Architecture:

```mermaid
flowchart LR
    U[Browser]
    G[Gateway<br/>localhost:8081<br/>serves frontend + /images]
    F[Frontend]
    B[Backend]
    W[Warehouse Service<br/>internal 4003]
    PS[Payment Service<br/>internal 4004]
    NS[Notification Service<br/>internal 4005]
    DS[Delivery Service<br/>internal 4006]
    L[LLM Service<br/>internal 4007]
    DB[(Postgres<br/>localhost:5432)]
    MQ[ActiveMQ<br/>localhost:8161 and 61616]
    C[Consumer<br/>localhost:4002]
    M[Mailpit<br/>localhost:8025]
    A[Ollama/DMR adapter<br/>local compatibility layer]
    O[Docker Model Runner<br/>Metal on Apple Silicon]

    U --> G
    G --> F
    G --> B
    G -->|warehouse + tracking paths| W
    G -->|payment paths| PS
    G -->|webhook + notification paths| NS
    G -->|delivery paths + /mfe/delivery/| DS
    G -->|four Ollama paths| L
    W -->|/internal/v1| B
    PS -->|/internal/v1| B
    L -->|/internal/v1| B
    W -->|schema warehouse| DB
    PS -->|schema payment| DB
    NS -->|schema notification| DB
    DS -->|schema delivery| DB
    NS -->|commerce emails| MQ
    B --> DB
    B -->|commerce events| MQ
    MQ -->|commerce events| W
    MQ -->|commerce events| PS
    MQ -->|commerce events| NS
    MQ -->|commerce events| DS
    MQ --> C
    C --> M
    L --> A
    A --> O
```

Quick verification:

```bash
./run-docker-compose.sh
```

That script waits for the main local services and endpoints to come up.

If you ever need to force cleanup after interrupted local runs, `--remove-orphans` remains a fallback, but it should no longer be part of normal profile switching.

Database access:

- host: `localhost`
- port: `5432`
- database: `testdb`
- user: `postgres`
- password: `postgres`

Connect with Docker:

```bash
docker compose exec postgres psql -U postgres -d testdb
```

Useful logs:

```bash
docker compose -f docker-compose.yml logs -f backend
docker compose -f docker-compose.yml logs -f gateway
docker compose -f docker-compose.yml logs -f consumer
```

Stop it with:

```bash
docker compose -f docker-compose.yml down
```

## Fault-injection lab and tracing

`docker-compose.chaos.yml` puts Toxiproxy between the services, the backend and
PostgreSQL (one proxy per link), so a class can break one link on purpose and
watch timeouts, 503s, outbox backlogs and feed cursors. One command drives it
(bash, curl and Docker only):

```bash
scripts/chaos up                     # running profile (else lightweight) + lab; make chaos-up
scripts/chaos backend-down warehouse # make chaos SCENARIO=backend-down TARGET=warehouse
scripts/chaos status                 # make chaos-status
scripts/chaos heal                   # make chaos-reset
scripts/chaos down                   # make chaos-down
```

`scripts/chaos list` shows every scenario (`backend-down`, `backend-slow`,
`backend-flaky`, `bandwidth`, `postgres-stall`, `postgres-down`,
`partition-<service>`). The Toxiproxy API listens on `127.0.0.1:8474`
(`TOXIPROXY_PORT`). Guide and guided exercises:
[docs-site/docs/reference/FAULT_INJECTION_LAB.md](docs-site/docs/reference/FAULT_INJECTION_LAB.md);
`scripts/verify-chaos-overlay.sh` runs every scenario against the published
images.

`scripts/chaos list` also has `broker-down`, `broker-slow` and
`partition-broker` for the broker transport below.

## Event broker transport

The backend publishes every commerce event twice over: as a row of its HTTP
feed (`GET /internal/v1/events`) and, with `EVENTS_TRANSPORT=broker`, through an
outbox relay to ActiveMQ Artemis, where warehouse-, payment- and
notification-service each have their own durable queue and dead-letter queue.
Same events, same JSON; only the transport differs
([docs-site/docs/reference/EVENT_BROKER_CONTRACT.md](docs-site/docs/reference/EVENT_BROKER_CONTRACT.md),
[ADR 7](docs-site/docs/reference/ARCHITECTURE_DECISIONS.md#adr-7-a-broker-transport-next-to-the-event-feed)).

| Stack | Transport |
| --- | --- |
| full (`docker-compose.yml`) and both production sites | broker |
| lightweight | feed |
| lightweight + `docker-compose.broker.yml` | broker (adds Artemis, about 300–400 MiB) |
| course compatibility stack | feed |

```bash
docker compose -f lightweight-docker-compose.yml -f docker-compose.broker.yml up -d
scripts/chaos up lightweight broker      # the same with the fault-injection lab
scripts/broker stat                      # queues, consumers, waiting messages, dead letters
scripts/broker poison warehouse          # watch redelivery and the dead-letter queue
```

The Artemis console is on `http://127.0.0.1:8161/console` (`admin` / `admin`).
The [broker exercises](docs-site/docs/reference/FAULT_INJECTION_LAB.md#broker-transport) compare
the transports; `scripts/verify-event-broker.sh` checks them against the
published images.

`docker-compose.tracing.yml` adds Jaeger (UI `http://127.0.0.1:16686`) and
turns OTLP export on in the backend, warehouse-, payment-, notification- and
llm-service: `make tracing-up` / `make tracing-down`, or
`scripts/chaos up lightweight tracing` (delivery-service exports no spans); see
[Tracing a request](docs-site/docs/operations/tracing.md#jaeger-traces).

## Docs assistant (opt-in, local only)

`docker-compose.rag.yml` adds `docs-rag`: Claude Code answers questions about this
stack with citations, from a knowledge base of every repository at the versions the
stack runs. Use it from the CLI or as an MCP server. It uses your own Anthropic API
key from the git-ignored `.env` (`ANTHROPIC_API_KEY=...`). It is never deployed
([ADR 11](docs-site/docs/reference/ARCHITECTURE_DECISIONS.md#adr-11-a-local-only-documentation-assistant)).

```bash
docker compose -f lightweight-docker-compose.yml -f docker-compose.rag.yml \
  run --rm docs-rag ask "Which profile uses the broker transport?"
claude mcp add docs-rag -- docker compose -f lightweight-docker-compose.yml \
  -f docker-compose.rag.yml run --rm -T docs-rag
```

Guide: [docs-site/docs/reference/DOCS_RAG.md](docs-site/docs/reference/DOCS_RAG.md).

## Server Profile

Use this for the deployed production-like environment: 23 long-running
containers (plus two one-shot `*-postgres-roles` services) serving
`awesome.byst.re` and `aitesters.byst.re`.

Server operations:

```bash
make ansible-ssh
make ansible-deploy
make ansible-verify
make ansible-cleanup
make ansible-reset-demo-state
make ansible-reset-aitesters-state
```

- `make ansible-ssh`: open a shell on the VPS using the Ansible/Vault connection settings
- `make ansible-deploy`: run the local preflight (server Compose config, strict docs build), converge the server stack and run post-deploy verification
- `make ansible-deploy-backend-upgrade`: prepare the release (asset mirror, env files, image pulls, docs build) while the old backends run, then stop both old backends, take a quiesced encrypted PostgreSQL backup, converge and verify (a failure before `docker compose up` restarts the stopped backends); use for incompatible database or ciphertext upgrades
- `make ansible-verify`: run health checks without changing deployment state
- `make ansible-cleanup`: run the checksum- and retention-guarded container cleanup
- `make ansible-reset-demo-state`: destructively reset Postgres and Mailpit-backed demo state, then redeploy
- `make ansible-reset-aitesters-state`: recreate the aitesters database (fresh volume), backend, warehouse-, payment-, notification- and delivery-service and reseed local demo data

Main public URLs:

- stable public playground: `https://awesome.byst.re/login`
- disposable API/UI testing sandbox: `https://aitesters.byst.re/login`

Other stable playground URLs:

- Swagger UI: `https://awesome.byst.re/swagger-ui/index.html` (definitions: "Backend", "Payment service", "Warehouse service", "Notification service" and "Delivery service")
- OpenAPI JSON: `https://awesome.byst.re/v3/api-docs`
- warehouse-service OpenAPI JSON: `https://awesome.byst.re/warehouse/v3/api-docs`
- payment-service OpenAPI JSON: `https://awesome.byst.re/payment/v3/api-docs`
- notification-service OpenAPI JSON: `https://awesome.byst.re/notification/v3/api-docs`
- delivery-service OpenAPI JSON: `https://awesome.byst.re/delivery/v3/api-docs`
- public parcel tracking: `https://awesome.byst.re/api/v1/tracking/{trackingNumber}`
- public courier tracking: `https://awesome.byst.re/api/v1/deliveries/track/{trackingCode}`
- sign in API: `https://awesome.byst.re/api/v1/users/signin`
- image through gateway: `https://awesome.byst.re/images/iphone.png`

Other aitesters sandbox URLs:

- Swagger UI: `https://aitesters.byst.re/swagger-ui/index.html` (definitions: "Backend", "Payment service", "Warehouse service", "Notification service" and "Delivery service")
- OpenAPI JSON: `https://aitesters.byst.re/v3/api-docs`
- sign in API: `https://aitesters.byst.re/api/v1/users/signin`
- local email outbox: `https://aitesters.byst.re/api/v1/local/email/outbox`
- image through gateway: `https://aitesters.byst.re/images/iphone.png`

For the long-lived domain and routing architecture, see [docs-site/docs/reference/PROFILE_URLS.md](docs-site/docs/reference/PROFILE_URLS.md).

Architecture:

```mermaid
flowchart LR
    U[Browser]
    G[Gateway<br/>host-based routing<br/>serves frontend + /images]
    F[Frontend]
    B[Backend]
    W[Warehouse Service<br/>internal, 160 MiB]
    PS[Payment Service<br/>internal, 160 MiB]
    NS[Notification Service<br/>internal, 160 MiB]
    DS[Delivery Service<br/>internal, 64 MiB]
    L[LLM Service<br/>internal, 64 MiB]
    AF[Aitesters Frontend]
    AB[Aitesters Backend<br/>aitesters profile]
    AW[Aitesters Warehouse Service<br/>internal]
    APS[Aitesters Payment Service<br/>internal]
    ANS[Aitesters Notification Service<br/>internal, local outbox]
    ADS[Aitesters Delivery Service<br/>internal]
    AL[Aitesters LLM Service<br/>internal]
    ADB[(aitesters-postgres<br/>internal only)]
    DB[(Postgres<br/>internal only)]
    MQ[ActiveMQ<br/>internal only]
    C[Consumer<br/>internal only]
    M[Mailpit<br/>private only]
    O[Ollama Mock<br/>internal only]
    T[Telegram<br/>operator alerts]
    WC[Waitcher<br/>external checks]

    U --> G
    G -->|awesome.byst.re| F
    G -->|awesome.byst.re /api| B
    G -->|awesome.byst.re warehouse paths| W
    G -->|awesome.byst.re payment paths| PS
    G -->|awesome.byst.re webhook + notification paths| NS
    G -->|awesome.byst.re delivery paths| DS
    G -->|awesome.byst.re Ollama paths| L
    W -->|/internal/v1| B
    PS -->|/internal/v1| B
    NS -->|/internal/v1| B
    L -->|/internal/v1| B
    W -->|schema warehouse| DB
    PS -->|schema payment| DB
    NS -->|schema notification| DB
    DS -->|schema delivery| DB
    MQ -->|commerce events| DS
    NS -->|commerce emails| MQ
    G -->|aitesters.byst.re| AF
    G -->|aitesters.byst.re /api| AB
    G -->|aitesters.byst.re warehouse paths| AW
    G -->|aitesters.byst.re payment paths| APS
    G -->|aitesters.byst.re webhook + notification paths| ANS
    G -->|aitesters.byst.re delivery paths| ADS
    G -->|aitesters.byst.re Ollama paths| AL
    AW -->|/internal/v1| AB
    APS -->|/internal/v1| AB
    ANS -->|/internal/v1| AB
    AL -->|/internal/v1| AB
    AB --> ADB
    AW -->|schema warehouse| ADB
    APS -->|schema payment| ADB
    ANS -->|schema notification| ADB
    ADS -->|schema delivery| ADB
    B --> DB
    B -->|commerce events| MQ
    AB -->|commerce events| MQ
    MQ --> C
    C --> M
    L --> O
    AL --> O
    WC -->|home, health, TLS| G
    WD[Host watchdog<br/>systemd timer] -->|containers, OOM,<br/>disk, backups| T
    WD -->|heartbeat| WC
```

Production hardening in this profile:

- only the gateway is published on the host
- Postgres is not published
- Mailpit UI is not published
- Mailpit SMTP is not published
- Mailpit API is not published
- ActiveMQ is internal-only
- the production PostgreSQL password is supplied by Ansible Vault and is not
  stored in Compose
- consumer metrics are internal-only
- warehouse-service (`4003`) is internal-only behind the gateway, receives only
  its JWT key, service token and database password through `.env.warehouse`,
  and runs as a Rust binary within a 160 MiB container limit
- payment-service (`4004`) is internal-only behind the gateway, receives only
  its service token, webhook secret and database password through
  `.env.payment`, and runs as a Rust binary within a 160 MiB limit
- notification-service (`4005`) is internal-only behind the gateway, receives
  only its service token, database password, broker credentials and webhook
  secret encryption key through `.env.notification`, and runs as a Rust
  binary within a 160 MiB limit; the backends run with
  `NOTIFICATIONS_DELIVERY=feed` and `WEBHOOKS_ENABLED=false`
- delivery-service (`4006`) is internal-only behind the gateway, receives its
  service token and database password through `.env.delivery`, consumes the
  commerce events from its own Artemis queue and runs as a Rust binary within
  a 64 MiB limit
- llm-service (`4007`) is internal-only behind the gateway (only the four
  Ollama paths reach it), has no database, calls the backend's internal API
  with its own token from `.env.llm` and runs within a 64 MiB limit
- the gateway answers `/internal/` with `404`; the backend internal API is
  reachable only from warehouse-, payment-, notification-, delivery- and
  llm-service on the Compose network
- no metrics stack runs in production (lean monitoring phase C, December
  2026): Waitcher checks the home page, `/actuator/health` and the TLS
  certificate of both sites from outside
- a host watchdog (systemd timer, no resident process) reports unhealthy,
  exited, restarting or missing containers, OOM kills, disk and memory
  exhaustion, failed or stale backups to a Vault-configured private Telegram
  chat, once per problem and once per recovery, and sends a heartbeat to
  Waitcher, which alerts when the heartbeats stop
- every long-running service has a Docker healthcheck (the distroless Rust
  images run their binary as the probe)
- the deployment contains a guarded 1 GiB swap role, but swap remains disabled on the current MIKR.US LXC host because its
  virtualization layer rejects `swapon`
- the backends, warehouse-, payment-, notification-, delivery- and
  llm-service, the consumer and the Ollama mock are Rust binaries using a few
  MiB each; every container has a memory limit
- aitesters backend, frontend, warehouse-, payment-, notification-, delivery-
  and llm-service are internal-only behind the same gateway; the sandbox has its own
  `aitesters-postgres`, signing key, service tokens and webhook secret, and the nightly reset recreates it from a fresh volume
- both public training backends use explicitly increased IP-keyed rate-limit
  capacities for repeated parallel API regression suites while retaining the
  original policy windows; per-account MFA and password-forgot limits stay at 20;
  see `docs-site/docs/reference/PROFILE_URLS.md` for the per-policy values
- images are served directly by the gateway
- the aitesters backend and frontend reuse the exact current application images;
  their sandbox behavior comes from runtime configuration, not stale releases
- deployment verification checks every running image against its reviewed
  immutable reference and exercises Artemis-to-consumer-to-Mailpit delivery
- unused images are pruned only after 30 days; the retired Artemis volume also
  requires a verified encrypted backup, no attachments, and the same retention
  period before removal

The watchdog runs on the VPS, so it cannot report the loss of the entire VPS;
its Waitcher heartbeat (`watchdog_waitcher_heartbeat_token`) covers that. See
[docs-site/docs/operations/monitoring.md](docs-site/docs/operations/monitoring.md).

Quick public verification:

```bash
curl -i https://awesome.byst.re/login
curl -i https://awesome.byst.re/v3/api-docs
curl -i https://awesome.byst.re/warehouse/v3/api-docs
curl -i https://awesome.byst.re/payment/v3/api-docs
curl -i https://awesome.byst.re/notification/v3/api-docs
curl -i https://awesome.byst.re/delivery/v3/api-docs
curl -i https://awesome.byst.re/images/iphone.png
curl -i https://awesome.byst.re/mailpit/api/v1/messages
curl -i https://aitesters.byst.re/login
curl -i https://aitesters.byst.re/v3/api-docs
curl -i https://aitesters.byst.re/warehouse/v3/api-docs
curl -i https://aitesters.byst.re/payment/v3/api-docs
curl -i https://aitesters.byst.re/notification/v3/api-docs
curl -i https://aitesters.byst.re/delivery/v3/api-docs
curl -i https://aitesters.byst.re/images/iphone.png
curl -i https://aitesters.byst.re/api/v1/local/email/outbox
```

Expected:

- `awesome.byst.re/login` returns `200`
- the AI Lab shell and recorded Attention deep route return `200`; this curl check does not verify the application session required to view course content
- `awesome.byst.re/v3/api-docs` returns `200`
- `awesome.byst.re/warehouse/v3/api-docs` returns `200`
- `awesome.byst.re/payment/v3/api-docs` returns `200`
- `awesome.byst.re/notification/v3/api-docs` returns `200`
- `awesome.byst.re/delivery/v3/api-docs` returns `200`
- `awesome.byst.re/images/iphone.png` returns `200`
- `awesome.byst.re/mailpit/api/v1/messages` returns `404`
- `aitesters.byst.re/login` returns `200`
- `aitesters.byst.re/v3/api-docs` returns `200`
- `aitesters.byst.re/warehouse/v3/api-docs` returns `200`
- `aitesters.byst.re/payment/v3/api-docs` returns `200`
- `aitesters.byst.re/notification/v3/api-docs` returns `200`
- `aitesters.byst.re/delivery/v3/api-docs` returns `200`
- `aitesters.byst.re/images/iphone.png` returns `200`
- `aitesters.byst.re/api/v1/local/email/outbox` returns `401` without a token

Server operations:

Deployment and server access are managed through Ansible. See [docs-site/docs/reference/ANSIBLE.md](docs-site/docs/reference/ANSIBLE.md), [docs-site/docs/reference/SSH_SERVER.md](docs-site/docs/reference/SSH_SERVER.md), and [docs-site/docs/reference/SSH_TUNNELLING.md](docs-site/docs/reference/SSH_TUNNELLING.md).

Tail backend logs on the server:

```bash
cd /opt/awesome-localstack
docker compose -f docker-compose.server.yml logs --tail=200 -f backend
```

Tail gateway logs:

```bash
cd /opt/awesome-localstack
docker compose -f docker-compose.server.yml logs --tail=200 -f gateway
```

Stop the server stack on the VPS with:

```bash
cd /opt/awesome-localstack
docker compose -f docker-compose.server.yml down
```

## Shared App Routes

Across the main profiles, the gateway serves:

- frontend pages under `/`
- backend API under `/api/v1/...`
- warehouse fulfilment, returns and purchasing paths under `/api/v1/...`,
  routed to warehouse-service, including shipment tracking
  (`/api/v1/orders/{id}/shipment/tracking`, public `/api/v1/tracking/{number}`)
  and the parcels of a split order (`/api/v1/orders/{id}/shipments`)
- card payment paths (`/api/v1/payments`, `/api/v1/admin/payments`,
  `/api/v1/orders/{id}/payments`) routed to payment-service
  (see `docs-site/docs/reference/PROFILE_URLS.md`)
- user webhooks and inboxes (`/api/v1/webhooks`, `/api/v1/webhook-inboxes`,
  `/api/v1/admin/webhooks`), the commerce email log
  (`/api/v1/notifications/...`) and the local notification outbox
  (`/api/v1/local/notifications/...`) routed to notification-service
- courier deliveries (`/api/v1/deliveries`, `/api/v1/deliveries/...`,
  `/api/v1/admin/deliveries/...`, `/api/v1/orders/{id}/delivery`) and the
  tracking micro-frontend (`/mfe/delivery/...`) routed to delivery-service
- exactly the four Ollama endpoints (`/api/v1/ollama/generate`,
  `/api/v1/ollama/chat`, `/api/v1/ollama/chat/tools`,
  `/api/v1/ollama/chat/tools/definitions`) routed to llm-service; any other
  `/api/v1/ollama/...` path stays on the backend
- Swagger UI under `/swagger-ui/...`, with a definition dropdown: "Backend",
  "Payment service", "Warehouse service", "Notification service" and
  "Delivery service"
- OpenAPI under `/v3/api-docs`, warehouse-service OpenAPI under
  `/warehouse/v3/api-docs`, payment-service OpenAPI under
  `/payment/v3/api-docs`, notification-service OpenAPI under
  `/notification/v3/api-docs` and delivery-service OpenAPI under
  `/delivery/v3/api-docs` (the backend's `/v3/api-docs.yaml` is still served
  but not listed)
- `/internal/` always returns `404`
- any other `/api` path outside the routed `/api/v1/...` APIs (for example
  `/api/v2/users`) returns `404` JSON `{"message":"Not found"}` instead of the SPA
- the documentation wiki under `/docs/` (MkDocs site built from `docs-site/`,
  served by the `docs` container; see `docs-site/docs/operations/docs-site.md`)
- public health status at `/actuator/health`; other actuator routes are blocked by the gateway
- traffic WebSocket under `/api/v1/ws-traffic`
- static images under `/images/...`

## Related Projects

- [backend-rs](https://github.com/slawekradzyminski/backend-rs)
- [vite-react-frontend](https://github.com/slawekradzyminski/vite-react-frontend)
- [jms-email-consumer-rs](https://github.com/slawekradzyminski/jms-email-consumer-rs)
- [warehouse-service-rs](https://github.com/slawekradzyminski/warehouse-service-rs)
- [payment-service-rs](https://github.com/slawekradzyminski/payment-service-rs)
- [notification-service-rs](https://github.com/slawekradzyminski/notification-service-rs)
- [delivery-service-rs](https://github.com/slawekradzyminski/delivery-service-rs)
- [llm-service-rs](https://github.com/slawekradzyminski/llm-service-rs)
- [ollama-mock-rs](https://github.com/slawekradzyminski/ollama-mock-rs)

## Troubleshooting

- If the app returns `502`, backend startup is usually still in progress.
- If Swagger generates the wrong host or scheme, inspect `/v3/api-docs` and check `.servers[0].url`.
- If images are missing in the app, check the gateway URL first.
- If nginx config changes do not seem to apply, recreate `gateway`.

For the native gRPC inventory API, see [the gRPC guide](docs-site/docs/reference/GRPC_INVENTORY.md).
The lightweight Compose override publishes it only on host loopback and uses the
same pinned backend release.

For equivalent REST, GraphQL, and native gRPC inventory exercises, see the
[protocol testing lab](docs-site/docs/reference/PROTOCOL_TESTING_LAB.md). For a ready-to-run lightweight
Docker exercise, use the [gRPC classroom runbook](docs-site/docs/reference/GRPC_TRAINING_RUNBOOK.md).
Traffic Monitor shows safe protocol summaries; the lab explains session headers,
HTTP versus execution status, and correlation IDs.
