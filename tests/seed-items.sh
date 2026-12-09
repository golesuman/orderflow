#!/usr/bin/env bash
# Seed the ITEM# catalog + one sample product image.
# Same single table, separate key-space (logical ownership, shared physical table).
# Idempotent: put_item overwrites the same keys on re-run.
# Local seed stock is deliberately huge so the k6 arrival-rate test does not
# exhaust inventory; use real stock values in a real catalog.
set -euo pipefail
export AWS_ENDPOINT_URL=http://localhost:4566 AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=us-east-1
TABLE=orderflow-orders-local
BUCKET=orderflow-assets-local

put_item() { # sku name price image_key stock
  aws dynamodb put-item --table-name "$TABLE" --item "{
    \"pk\": {\"S\": \"ITEM#$1\"}, \"sk\": {\"S\": \"METADATA\"},
    \"name\": {\"S\": \"$2\"}, \"price\": {\"N\": \"$3\"}, \"image_key\": {\"S\": \"$4\"},
    \"stock\": {\"N\": \"$5\"}
  }" >/dev/null && echo "item $1"
}
put_item "SKU-1" "Everyday Mug" "1299" "sku-1.jpg" "1000000"
put_item "SKU-2" "Pour-Over Dripper" "2499" "sku-2.jpg" "1000000"
put_item "SKU-3" "Gooseneck Kettle" "5999" "sku-3.jpg" "1000000"

# 1px placeholder product shot (proves the S3->OAC path accepts objects;
# CloudFront serves whatever is under /assets/* once cached).
python3 -c "from PIL import Image; Image.new('RGB',(1,1),(200,200,200)).save('/tmp/sku-1.jpg')"
aws s3 cp /tmp/sku-1.jpg "s3://$BUCKET/assets/sku-1.jpg" --only-show-errors 2>/dev/null \
  || aws s3 cp /tmp/sku-1.jpg "s3://$BUCKET/assets/sku-1.jpg"
echo "seeded catalog + sample image"
