# orderflow

Event-driven order pipeline on AWS: API Gateway → Lambda → EventBridge → Lambda → DynamoDB, with modular Terraform, three environments, and a local simulation on [floci](https://floci.io).

```mermaid
flowchart LR
    Client(["fa:fa-user Client"])
    CF["fa:fa-globe CloudFront<br/>CDN, TLS"]
    WAF{"fa:fa-shield WAF<br/>managed + rate rules"}
    APIGW["fa:fa-server API Gateway<br/>POST /orders"]
    H["fa:fa-bolt api-handler<br/>validate + idempotent write"]
    DDB[("fa:fa-database DynamoDB<br/>orders + IDEM")]
    BUS{{"fa:fa-envelope EventBridge bus<br/>OrderPlaced / InventoryReserved"}}
    INV["fa:fa-bolt inventory<br/>CREATED to RESERVED"]
    NOT["fa:fa-bell notifier<br/>RESERVED to NOTIFIED"]
    SM["fa:fa-key Secrets Manager<br/>webhook, ARN in env only"]
    DLQ[/"fa:fa-exclamation-triangle SQS DLQ<br/>14-day retention"/]
    ARC["fa:fa-archive Archive<br/>7-day replay"]
    CW["fa:fa-chart-line CloudWatch<br/>SLO dashboard + alarms"]

    Client --> CF --> WAF --> APIGW --> H
    H <--> DDB
    H --> BUS
    BUS --> INV --> DDB
    BUS --> NOT --> DDB
    NOT -.-> SM
    BUS -.-> DLQ
    BUS -.-> ARC
    APIGW -.-> CW
    H -.-> CW
    INV -.-> CW
    NOT -.-> CW
    DLQ -.-> CW

    classDef edge fill:#FF9900,stroke:#232F3E,color:#232F3E
    classDef core fill:#E6F1FF,stroke:#232F3E,color:#232F3E
    class CF,WAF,APIGW edge
    class H,INV,NOT,DDB,BUS core
```

Sequence + failure-path diagrams: [docs/architecture.md](docs/architecture.md).

Delivery is **at-least-once everywhere**; correctness comes from **idempotent
consumers** (idempotency-key claims, `attribute_not_exists` / conditional
status transitions). Duplicates are harmless no-ops; losses are recovered by
re-emit-on-retry (see [Failure handling](#failure-handling)).

## Layout

```
orderflow/
  infra/modules/{api-gw,eventbridge,lambda,dynamodb,edge,iam,observability}/
  infra/envs/{dev,staging,prod}/   # same modules, own backend key + tfvars
  infra/envs/local/                # floci: dummy creds, local state, no edge Pro dependency? (edge included — floci supports WAF+CloudFront)
  services/{api-handler,inventory,notifier}/   # Python 3.12, ARM64, one small zip each
  tests/k6/{load.js,abuse.js}      # legit p95 test + WAF abuse test (real AWS only)
  tests/seed-local.sh              # end-to-end local run + poll to NOTIFIED
```

## Prerequisites

| | local | real AWS |
|---|---|---|
| runtime | Docker + `floci` CLI | AWS SSO profile (no static keys) |
| IaC | Terraform ≥ 1.9 | Terraform ≥ 1.9, S3 backend bucket |
| load | k6 (optional) | k6 |

`eval $(floci env)` (or the repo's pasted equivalent: `AWS_ENDPOINT_URL=http://localhost:4566`, `test`/`test`, `us-east-1`) points everything at the emulator.

## Quickstart — local (floci)

```bash
floci start                                  # or: make up-local
make apply-local                             # package → S3 → Terraform → secret value
make seed-local                              # POST /orders, poll to NOTIFIED
make down-local                              # floci stop
```

Expected: `FLOW OK: CREATED -> RESERVED -> NOTIFIED`, SLO dashboard skipped
locally (CloudWatch metrics are stubbed on emulators).

## Quickstart — real AWS (dev)

```bash
aws sso login
# one-time: create versioned artifact + tfstate buckets, copy *.tfvars.example → *.tfvars (gitignored)
make package TAG=v$(date +%Y%m%d).$(git rev-parse --short HEAD)
# upload zips, terraform init -backend-config=... , plan, apply — see Makefile (plan/apply/seed)
make k6-load                                  # p95 < 250ms @ 100 VUs
```

## Promotion (tags, not SHAs)

CI builds zips once, tags `v<date>.<short-sha>` (e.g. `v20261208.a3b6459`),
uploads versioned to S3. Envs pin `lambda_version_tag`: dev tracks newest,
staging/prod pin explicit tags. The tag resolves to an immutable S3 version
ID + `source_code_hash` in state — human-readable pointer, auditable artifact.
Never use floating tags (`latest`, `prod`) as deploy inputs.

Rollback = point the tag at the previous release (same shape as
Knative-revision rollbacks).

## Secrets

Terraform creates secret *containers* only (`ignore_changes`, value set
out-of-band — never in state, plan output, or CI logs). Lambdas receive the
secret **ARN** as env (`*_SECRET_ARN`) + scoped `secretsmanager:GetSecretValue`,
and resolve the value at runtime via Powertools with cold-start caching.
CI deploys via GitHub OIDC role (`infra/modules/iam`); humans use SSO.
`*.tfvars` with real values are gitignored.

## Failure handling

| layer | behavior |
|---|---|
| client retry, same key | `200 deduplicated`; stuck `CREATED` re-emits (`reemitted: true`); dead-writer IDEM recovers (`201 recovered`) |
| EventBridge invoke | 3 retries over ~1h, then SQS DLQ (14d retention) + CloudWatch alarm |
| bulk replay | bus archive (7d): `aws events start-replay --event-source-arn … --destination-arn <bus>` |
| deploy gone wrong | weighted alias / tag rollback; `terraform destroy` per env |

## DDoS posture (real AWS)

CloudFront → WAF (managed CommonRuleSet + KnownBadInputs + 300 req/5min/IP
rate rule on `/orders`) → API GW stage throttle + usage plan. Shield Standard
is automatic ($0); Shield Advanced ($3k/mo) is out of scope. `tests/k6/abuse.js`
expects 403/429 while legit p95 holds.

**Honest limits of the local sim:** floci emulates the control plane — WAF
ACLs, rules, and the distribution apply and list correctly, but nothing
actually scrubs traffic, and Shield has no API to emulate. The abuse test only
means something against real AWS.

## SLOs

- API `POST /orders` p95 < 250ms @ 100 VUs · error rate < 1%
- Consumer lag (bus → DynamoDB write) p95 < 5s
- Zero `Throttles` / `FailedInvocations`; DLQ depth alarm at > 0

## Cleanup

```bash
make destroy ENV=dev     # real AWS env teardown
make down-local          # stop floci (state persists in its volume)
```
