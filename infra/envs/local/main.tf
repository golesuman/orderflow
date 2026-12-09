terraform {
  required_version = ">= 1.9"
  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 5.60" }
  }
  # Local state on purpose: nothing leaves the laptop.
  backend "local" {}
}

# Dummy creds + all traffic to LocalStack. No real AWS touched.
provider "aws" {
  region                      = "us-east-1"
  access_key                  = "test"
  secret_key                  = "test"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
  endpoints {
    apigatewayv2   = "http://localhost:4566"
    lambda         = "http://localhost:4566"
    events         = "http://localhost:4566"
    dynamodb       = "http://localhost:4566"
    sqs            = "http://localhost:4566"
    s3             = "http://localhost:4566"
    logs           = "http://localhost:4566"
    iam            = "http://localhost:4566"
    secretsmanager = "http://localhost:4566"
    cloudwatch     = "http://localhost:4566"
  }
  default_tags { tags = { Project = "orderflow", Env = "local", ManagedBy = "terraform" } }
}

# Artifact bucket lives in LocalStack for simulation.
resource "aws_s3_bucket" "artifacts" {
  bucket = "orderflow-artifacts-local"
}

resource "aws_s3_bucket_versioning" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id
  versioning_configuration { status = "Enabled" }
}

module "table" {
  source  = "../../modules/dynamodb"
  project = "orderflow"
  env     = "local"
}

module "api_handler" {
  source            = "../../modules/lambda"
  project           = "orderflow"
  env               = "local"
  name              = "api-handler"
  s3_bucket         = aws_s3_bucket.artifacts.id
  s3_key            = "lambdas/api-handler/${var.lambda_version_tag}.zip"
  s3_object_version = var.lambda_version_id != "" ? var.lambda_version_id : null
  source_code_hash  = var.lambda_code_hash != "" ? var.lambda_code_hash : try(filebase64sha256("${path.module}/../../../build/api-handler.zip"), "")
  table_arn         = module.table.table_arn
  env_vars = {
    TABLE_NAME  = module.table.table_name
    EDGE_DOMAIN = module.edge.distribution_domain
  }
}

module "inventory" {
  source                   = "../../modules/lambda"
  project                  = "orderflow"
  env                      = "local"
  name                     = "inventory"
  s3_bucket                = aws_s3_bucket.artifacts.id
  s3_key                   = "lambdas/inventory/${var.lambda_version_tag}.zip"
  s3_object_version        = var.lambda_version_id != "" ? var.lambda_version_id : null
  source_code_hash         = var.lambda_code_hash != "" ? var.lambda_code_hash : try(filebase64sha256("${path.module}/../../../build/inventory.zip"), "")
  timeout_s                = 15
  reserved_concurrency     = 10
  table_arn                = module.table.table_arn
  bus_arn                  = module.bus.bus_arn
  allow_eventbridge_invoke = true
  env_vars = {
    TABLE_NAME = module.table.table_name
  }
}

module "notifier" {
  source                   = "../../modules/lambda"
  project                  = "orderflow"
  env                      = "local"
  name                     = "notifier"
  s3_bucket                = aws_s3_bucket.artifacts.id
  s3_key                   = "lambdas/notifier/${var.lambda_version_tag}.zip"
  s3_object_version        = var.lambda_version_id != "" ? var.lambda_version_id : null
  source_code_hash         = var.lambda_code_hash != "" ? var.lambda_code_hash : try(filebase64sha256("${path.module}/../../../build/notifier.zip"), "")
  table_arn                = module.table.table_arn
  bus_arn                  = module.bus.bus_arn
  allow_eventbridge_invoke = true
  create_secret            = true
  secret_name_suffix       = "webhook"
  env_vars = {
    TABLE_NAME = module.table.table_name
  }
}

module "bus" {
  source               = "../../modules/eventbridge"
  project              = "orderflow"
  env                  = "local"
  inventory_target_arn = module.inventory.function_arn
  notifier_target_arn  = module.notifier.function_arn
}

module "publisher" {
  source            = "../../modules/lambda"
  project           = "orderflow"
  env               = "local"
  name              = "publisher"
  s3_bucket         = aws_s3_bucket.artifacts.id
  s3_key            = "lambdas/publisher/${var.lambda_version_tag}.zip"
  s3_object_version = var.lambda_version_id != "" ? var.lambda_version_id : null
  source_code_hash  = var.lambda_code_hash != "" ? var.lambda_code_hash : try(filebase64sha256("${path.module}/../../../build/publisher.zip"), "")
  memory_mb         = 128
  timeout_s         = 30
  bus_arn           = module.bus.bus_arn
  stream_arn        = module.table.stream_arn
  enable_stream     = true
  env_vars = {
    BUS_NAME = module.bus.bus_name
  }
}

module "api" {
  source                = "../../modules/api-gw"
  project               = "orderflow"
  env                   = "local"
  handler_invoke_arn    = module.api_handler.function_arn
  handler_function_name = module.api_handler.function_name
}

module "assets" {
  source  = "../../modules/assets"
  project = "orderflow"
  env     = "local"
}

module "edge" {
  source                        = "../../modules/edge"
  project                       = "orderflow"
  env                           = "local"
  api_endpoint                  = module.api.endpoint
  assets_bucket_id              = module.assets.bucket_id
  assets_bucket_arn             = module.assets.bucket_arn
  assets_bucket_regional_domain = module.assets.bucket_regional_domain
  rate_limit_per_5min           = 300
}

output "api_id" { value = module.api.api_id }
output "edge_domain" { value = module.edge.distribution_domain }
output "notifier_secret_arn" {
  value     = module.notifier.secret_arn
  sensitive = true
}
