# Reference documents

These pages are the detailed records behind the wiki: contracts, runbooks and
release history. Their sources are in `docs-site/docs/reference/`.

| Document | Topic |
| --- | --- |
| [Student guide](STUDENT_GUIDE.md) | Classroom walkthrough of the lightweight profile |
| [Profile URLs](PROFILE_URLS.md) | Every URL and port per profile, gateway route maps, rate limits |
| [Commerce features](COMMERCE_FULFILMENT.md) | What students can test in the commerce features, demo data |
| [Warehouse service contract](WAREHOUSE_SERVICE_CONTRACT.md) | Boundary between backend and warehouse-service, tracking addendum |
| [Payment service contract](PAYMENT_SERVICE_CONTRACT.md) | Boundary between backend and payment-service |
| [Notification service contract](NOTIFICATION_SERVICE_CONTRACT.md) | Boundary between backend and notification-service |
| [LLM service contract](LLM_SERVICE_CONTRACT.md) | llm-service, the Ollama API split out of the backend |
| [Delivery service contract](DELIVERY_SERVICE_CONTRACT.md) | delivery-service, the last-mile courier and tracking micro-frontend |
| [Distributed lab contracts](DISTRIBUTED_LAB_CONTRACTS.md) | Cross-repository contracts: reservation expiry, notifications, multiple warehouses, tracing |
| [Inventory ownership contract](INVENTORY_OWNERSHIP_CONTRACT.md) | warehouse-service owns the stock ledger; backend stock commands and projection |
| [Event feed](EVENT_FEED.md) | The backend's pull feed of domain events and how the services consume it |
| [Event broker transport](EVENT_BROKER_CONTRACT.md) | The ActiveMQ Artemis transport next to the event feed |
| [Architecture decisions](ARCHITECTURE_DECISIONS.md) | ADRs: pull event feed, fulfilment read model, per-service outboxes, one PostgreSQL server, notifications and stock ownership |
| [Docs assistant](DOCS_RAG.md) | The opt-in, local-only docs assistant: Claude Code over every repository, through the CLI and MCP |
| [Webhooks](WEBHOOKS.md) | Payment result signatures and user webhooks |
| [gRPC inventory](GRPC_INVENTORY.md), [gRPC training runbook](GRPC_TRAINING_RUNBOOK.md), [Protocol testing lab](PROTOCOL_TESTING_LAB.md) | REST, GraphQL and gRPC exercises |
| [Fault-injection lab](FAULT_INJECTION_LAB.md) | Toxiproxy overlay, `scripts/chaos`, scenarios and guided exercises |
| [Course compatibility](COURSE_COMPATIBILITY.md) | Running the frozen course suite against disposable backends |
| [Bug mode plan](BUG_MODE_PLAN.md) | Design of the opt-in training stack with planted bugs |
| [Ansible](ANSIBLE.md), [SSH server](SSH_SERVER.md), [SSH tunnelling](SSH_TUNNELLING.md) | Production operations |
| [Container releases](CONTAINER_RELEASES.md) | Release history and the current compatibility set |
| [Production monitoring plan](PRODUCTION_MONITORING_PLAN.md), [Production backups](PRODUCTION_BACKUPS.md), [Production edge proxy](PRODUCTION_EDGE_PROXY.md) | Monitoring, backups and the edge |
