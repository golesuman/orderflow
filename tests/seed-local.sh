#!/usr/bin/env bash
# End-to-end simulation against floci (or any :4566 LocalStack-compatible emulator).
# POST /orders -> poll DynamoDB for CREATED -> RESERVED -> NOTIFIED.
# Requires: aws cli, jq. Uses throwaway test/test creds — nothing real.
set -euo pipefail

export AWS_ENDPOINT_URL=http://localhost:4566
export AWS_ACCESS_KEY_ID=test
export AWS_SECRET_ACCESS_KEY=test
export AWS_DEFAULT_REGION=us-east-1

API_ID=$(cd infra/envs/local && terraform output -raw api_id)
# HTTP API ($default stage): path has no stage segment; gateway routing
# needs the execute-api Host header (bare localhost:4566 falls through to S3).
HOST="$API_ID.execute-api.localhost.localstack.cloud"
BASE="http://localhost:4566"
KEY="seed-$(date +%s)"

echo "POST /orders @ $BASE (Host: $HOST)"
RESP=$(curl -s -X POST "$BASE/orders" \
  -H "Host: $HOST" \
  -H 'Content-Type: application/json' \
  -H "Idempotency-Key: $KEY" \
  -d '{"customer_id":"seed-1","items":[{"sku":"SKU-1","qty":1}]}')
echo "$RESP"
ORDER=$(echo "$RESP" | jq -r .order_id)
[ "$ORDER" != "null" ] && [ -n "$ORDER" ] || { echo "no order_id — abort"; exit 1; }

echo "polling order $ORDER ..."
for i in $(seq 1 30); do
  STATUS=$(aws dynamodb get-item \
    --table-name orderflow-orders-local \
    --key "{\"pk\":{\"S\":\"ORDER#$ORDER\"},\"sk\":{\"S\":\"METADATA\"}}" \
    --query 'Item.status.S' --output text 2>/dev/null || echo MISSING)
  echo "  [$i] status=$STATUS"
  [ "$STATUS" = "NOTIFIED" ] && { echo "FLOW OK: CREATED -> RESERVED -> NOTIFIED"; exit 0; }
  sleep 2
done
echo "FLOW FAILED: never reached NOTIFIED"; exit 1
