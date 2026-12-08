# Architecture — orderflow

## Request sequence (happy path)

```mermaid
sequenceDiagram
    participant C as Client
    participant E as Edge (CF + WAF + API GW)
    participant H as api-handler
    participant D as DynamoDB
    participant B as EventBridge
    participant I as inventory
    participant N as notifier
    C->>E: POST /orders + Idempotency-Key
    E->>H: proxy
    H->>D: validate SKUs (ITEM# batch read)
    H->>D: claim IDEM (attribute_not_exists)
    H->>D: put ORDER (CREATED, price snapshot)
    H->>B: PutEvents OrderPlaced (ids only)
    H-->>C: 201 order_id + items[] (name, price, image_url)
    B->>I: OrderPlaced
    I->>D: CREATED to RESERVED (conditional)
    I->>B: PutEvents InventoryReserved
    B->>N: InventoryReserved
    N->>D: RESERVED to NOTIFIED (conditional)
    Note over H,D: replays no-op via conditions
```

## Failure and replay paths

```mermaid
flowchart TD
    F["Lambda raises, or rule exhausts 3 retries"] --> Q["SQS DLQ, 14d + alarm"]
    Q --> FIX["fix cause"]
    FIX --> R1["re-emit single event (PutEvents)"]
    FIX --> R2["archive replay: start-replay over time window"]
    R1 --> OK["idempotent consumers absorb"]
    R2 --> OK
    DUP["client retry, same Idempotency-Key"] --> S{"order status?"}
    S -->|missing| REC["write fresh + emit (recovered)"]
    S -->|CREATED| REM["re-emit OrderPlaced (reemitted)"]
    S -->|RESERVED / NOTIFIED| DED["200 deduplicated"]
```

## Why this shape

- **Chained rules, not fan-out:** `OrderPlaced` feeds inventory only;
  `InventoryReserved` feeds notifier only. No races, no cross-talk.
- **Thin events:** bus carries ids, never payloads — stays far under the
  256 KB event limit and keeps rules fast.
- **At-least-once bus, idempotent edges:** duplicates are absorbed by
  conditional writes; losses are recovered by re-emit. Effective
  exactly-once without a relay component (no outbox — single writer).
- **Edge:** CloudFront (no caching on POSTs) + WAF managed groups + rate
  rule, then API GW throttling as the second layer.
