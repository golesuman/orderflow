# Backend config passed via -backend-config (never hardcoded creds):
# terraform init \
#   -backend-config="bucket=orderflow-tfstate-ACCOUNTID" \
#   -backend-config="key=orderflow/staging/terraform.tfstate" \
#   -backend-config="region=ap-south-1" \
#   -backend-config="use_lockfile=true"
