---
title: Home
---

# Awesome LocalStack Wiki

Awesome Testing is a **training e-commerce platform**: a small but realistic shop
whose only purpose is to be tested. Students practise UI, API, contract,
performance, security and AI-assisted testing against it, locally with Docker
Compose or on the public deployments.

This wiki explains how every part works — the services and how they talk to
each other, the business rules behind each feature, and how the stack is run
and deployed — so you can design meaningful tests instead of guessing.

<div class="grid cards" markdown>

-   :material-sitemap: **[Architecture](architecture/index.md)**

    Services, ports, Compose profiles, gateway routing, authentication and
    service-to-service trust.

-   :material-cart-outline: **[Business flows](flows/index.md)**

    Sign-up to delivery: cart, checkout, payments, fulfilment, tracking,
    returns, emails and webhooks, with sequence and state diagrams.

-   :material-server: **[Operations](operations/index.md)**

    Running each profile locally, API explorers, production deployment with
    Ansible, monitoring, backups and troubleshooting.

-   :material-test-tube: **[For testers](testers/index.md)**

    Interesting test scenarios per feature: boundaries, race conditions,
    idempotency, failure injection and security checks.

</div>

## The platform in one picture

```mermaid
flowchart LR
    U([You]) --> G[gateway]
    G --> F[shop UI]
    G --> W[warehouse-service]
    G --> B[backend]
    G --> P[payment-service]
    G --> N[notification-service]
    G --> D[delivery-service]
    G --> L[llm-service]
    subgraph PG[PostgreSQL]
        PUB[(schema public)]
        WH[(schema warehouse)]
        PAY[(schema payment)]
        NOT[(schema notification)]
        DEL[(schema delivery)]
    end
    B --> PUB
    B -->|stock commands| W
    W --> WH
    P --> PAY
    N --> NOT
    D --> DEL
    L -->|internal API| B
```

The **gateway** sends each path to the right service. The **backend** owns
users, products, carts and orders; **warehouse-service** ships parcels and
handles returns; **payment-service** charges test cards;
**notification-service** sends webhooks and commerce emails;
**delivery-service** runs the last-mile courier and serves the delivery
tracking micro-frontend; **llm-service** answers the LLM chat and generate API.
The small services ask the backend for order data, report back to it and read
its commerce events. Emails sit behind ActiveMQ, the model behind llm-service;
see [Architecture](architecture/index.md).

## Where it runs

| Environment | URL | Notes |
| --- | --- | --- |
| Lightweight profile (local) | `http://localhost:8081/` | Everyday local stack; data resets on recreate |
| Full profile (local) | `http://localhost:8081/` | Adds ActiveMQ, email consumer, Mailpit, a real local LLM |
| Stable public playground | `https://awesome.byst.re/` | Production; no demo users, bootstrap catalog only |
| Disposable sandbox | `https://aitesters.byst.re/` | Separate database, reset every night |
| This wiki | `/docs/` on every gateway above | Built from `docs-site/` in `awesome-localstack` |

!!! tip "New here?"
    Start with [Running locally](operations/running-locally.md), sign in as
    `client` / `client`, then follow the [end-to-end order journey](flows/index.md#the-order-journey).

## Versions documented

This wiki describes the all-Rust release set deployed on 1 December 2026:
backend-rs 1.2.0, warehouse-service-rs, payment-service-rs and
notification-service-rs 1.1.0, delivery-service-rs 1.0.0, llm-service-rs
1.0.0, consumer-rs 1.0.0, ollama-mock-rs 1.2.0 and frontend 3.16.0, on
PostgreSQL 19 and ActiveMQ Artemis 2.55. The Compose files pin the exact images; see
[Releases and image pinning](operations/releases.md) for the current state of
the pins.
