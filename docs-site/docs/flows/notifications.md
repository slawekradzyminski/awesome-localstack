# Notifications

**notification-service** (port 4005) reacts to commerce events: it sends user
webhooks and the customer's commerce emails. It never receives a call from the
backend; it reads the backend's [event feed](../reference/EVENT_FEED.md) every
5 seconds, or its own Artemis queue with the
[broker transport](../operations/event-broker.md) (full profile and
production).

```mermaid
flowchart LR
    B[backend] -->|same transaction| F[(domain_events)]
    N[notification-service] -.->|polls every 5 s| F
    N -->|webhook types| D[(webhook_deliveries)] --> U[subscriber URL or inbox]
    N -->|notification.requested| E[(notification_emails)]
    E -->|jms| Q[ActiveMQ email queue] --> C[consumer] --> M[Mailpit]
    E -->|local-outbox| L[GET /api/v1/local/notifications/outbox]
```

| What | Endpoint | Notes |
| --- | --- | --- |
| Webhooks and inboxes | `/api/v1/webhooks`, `/api/v1/webhook-inboxes`, `GET /api/v1/admin/webhooks` | Same API the backend served before the split; see [User webhooks](webhooks.md) |
| My commerce emails | `GET /api/v1/notifications/emails?page&size` | Newest first, recipient masked; admins may pass `username` |
| Local outbox | `GET /api/v1/local/notifications/outbox` | Lightweight profile and the aitesters sandbox (key-protected there) |
| OpenAPI | `/notification/v3/api-docs` | |

Timing: an event becomes visible in the feed once its transaction commits, so a
delivery or an email leaves up to 5 s (one poll) after the change. When the backend is down
(`scripts/chaos backend-down notification`) nothing new is read; when a
receiver or the broker is down, deliveries and emails wait in the service's
outboxes (`notification_outbox_pending` at `/actuator/prometheus`) and are retried.

On its first start notification-service imports the backend's existing
subscriptions and inboxes (ids and secrets kept), so moving to 3.21.0 does not
break subscribers. Details: [notification-service contract](../reference/NOTIFICATION_SERVICE_CONTRACT.md),
[ADR 5](../reference/ARCHITECTURE_DECISIONS.md#adr-5-notifications-move-out-of-the-backend).

## Test ideas

- Subscribe an inbox to `order.paid`, pay an order and compare the delivery's
  `X-Request-Id` with the payment request's id.
- Pay an order and find `PAYMENT_RECEIVED` in `GET /api/v1/notifications/emails`;
  another user must not see it.
- Stop the event flow with `scripts/chaos partition-notification`, change
  orders, heal, and check nothing was lost or duplicated.
