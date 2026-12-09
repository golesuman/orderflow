# Architecture — orderflow

## Request sequence (happy path)

```mermaid
sequenceDiagram
    participant C as Client
    participant E as Edge (CF + WAF + API GW)
    participant H as api-handler
    participant D as DynamoDB
    participant P as publisher
    participant B as EventBridge
    participant I as inventory
    participant N as notifier
    C->>E: POST /orders + Idempotency-Key
    E->>H: proxy
    H->>D: BatchGetItem catalog (SKUs, price, image key)
    H->>D: claim IDEM + put ORDER (CREATED)
    H-->>C: 201 order_id + items[] (name, price, image_url)
    D-->>P: stream INSERT (CREATED)
    P->>B: PutEvents OrderPlaced
    B->>I: OrderPlaced
    I->>D: TransactWrite: stock -qty + status RESERVED
    D-->>P: stream MODIFY (RESERVED)
    P->>B: PutEvents InventoryReserved
    B->>N: InventoryReserved
    N->>D: RESERVED -> NOTIFIED
    Note over H,D: replays no-op via conditional writes
```

## Out-of-stock path

```mermaid
sequenceDiagram
    participant B as EventBridge
    participant I as inventory
    participant D as DynamoDB
    participant P as publisher
    participant N as notifier
    B->>I: OrderPlaced
    I->>D: TransactWrite: stock >= qty? + CREATED -> RESERVED
    D-->>I: TransactionCanceledException (stock condition)
    I->>D: status CREATED -> REJECTED
    D-->>P: stream MODIFY (REJECTED)
    P->>B: PutEvents InventoryRejected
    B->>N: InventoryRejected
    N-->>N: send rejection webhook (no status change)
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
    S["stream publisher PutEvents fails"] --> SR["Lambda retries the shard until success"]
    SR --> OK
    W["webhook fails"] --> WR["notifier raises; EventBridge retries, then DLQ"]
    DUP["client retry, same customer + key"] --> S2{"order status?"}
    S2 -->|missing| REC["write fresh (recovered)"]
    S2 -->|CREATED| CUR["return current state; stream owns the event"]
    S2 -->|RESERVED / NOTIFIED / REJECTED| DED["200 deduplicated"]
```

## Why this shape

- **Order write is the source of truth.** A DynamoDB Streams publisher emits
  `OrderPlaced` from the `INSERT`, so a persisted order cannot lose its event
  between the write and `PutEvents`. The publisher retries the shard; the bus
  still has its 7-day archive for manual replay.
- **Atomic stock reservation.** `inventory` runs one DynamoDB transaction:
  conditional `ADD stock -qty` for every SKU plus `CREATED → RESERVED`. A stock
  failure rolls back the whole transaction and marks the order `REJECTED`;
  there is no partial reservation or oversell.
- **No status GSI.** The old `STATUS#<state>` GSI put every order in one
  partition per state and was never read. A `CUSTOMER#<id>` GSI should be added
  together with the order-history API.
- **Thin events.** The bus carries ids, never payloads — stays far under the
  256 KB event limit and keeps rules fast.
- **At-least-once bus, idempotent edges.** Duplicates are absorbed by
  conditional writes; losses are recovered by stream retries, re-emit, or
  archive replay. Notifications are also at-least-once: a webhook failure
  raises, is retried, then lands in the DLQ rather than being marked delivered.
- **Edge.** CloudFront (no caching on POSTs) + WAF managed groups + rate rule,
  then API GW throttling as the second layer.

## Deliberate gaps

User authentication/tenant isolation and a customer order-history API are not
included. Do not expose the current API to public users until an authorizer
(Cognito/JWT or your IdP) derives `customer_id` from the token and per-user
quotas are in place.
