terraform {
  required_version = ">= 1.9"
  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 5.60" }
  }
  # S3 native locking (use_lockfile), one key per env.
  backend "s3" {}
}

provider "aws" {
  region = var.region
  default_tags { tags = { Project = "orderflow", Env = "staging", ManagedBy = "terraform" } }
}

# CLOUDFRONT-scope WAF must live in us-east-1.
provider "aws" {
  alias  = "use1"
  region = "us-east-1"
  default_tags { tags = { Project = "orderflow", Env = "staging", ManagedBy = "terraform" } }
}

module "table" {
  source  = "../../modules/dynamodb"
  project = "orderflow"
  env     = "staging"
}

module "api_handler" {
  source            = "../../modules/lambda"
  project           = "orderflow"
  env               = "staging"
  name              = "api-handler"
  s3_bucket         = var.artifact_bucket
  s3_key            = "lambdas/api-handler/${var.lambda_version_tag}.zip"
  s3_object_version = var.lambda_version_id != "" ? var.lambda_version_id : null
  source_code_hash  = var.lambda_code_hash
  memory_mb         = 256
  timeout_s         = 10
  table_arn         = module.table.table_arn
  tracing_mode      = "Active"
  env_vars = {
    TABLE_NAME  = module.table.table_name
    EDGE_DOMAIN = module.edge.distribution_domain
  }
}

module "inventory" {
  source                   = "../../modules/lambda"
  project                  = "orderflow"
  env                      = "staging"
  name                     = "inventory"
  s3_bucket                = var.artifact_bucket
  s3_key                   = "lambdas/inventory/${var.lambda_version_tag}.zip"
  s3_object_version        = var.lambda_version_id != "" ? var.lambda_version_id : null
  source_code_hash         = var.lambda_code_hash
  memory_mb                = 256
  timeout_s                = 15
  reserved_concurrency     = 10 # backpressure on the writer
  table_arn                = module.table.table_arn
  bus_arn                  = module.bus.bus_arn
  tracing_mode             = "Active"
  allow_eventbridge_invoke = true
  env_vars = {
    TABLE_NAME = module.table.table_name
  }
}

module "notifier" {
  source                   = "../../modules/lambda"
  project                  = "orderflow"
  env                      = "staging"
  name                     = "notifier"
  s3_bucket                = var.artifact_bucket
  s3_key                   = "lambdas/notifier/${var.lambda_version_tag}.zip"
  s3_object_version        = var.lambda_version_id != "" ? var.lambda_version_id : null
  source_code_hash         = var.lambda_code_hash
  memory_mb                = 256
  timeout_s                = 10
  table_arn                = module.table.table_arn
  bus_arn                  = module.bus.bus_arn
  tracing_mode             = "Active"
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
  env                  = "staging"
  inventory_target_arn = module.inventory.function_arn
  notifier_target_arn  = module.notifier.function_arn
}

module "publisher" {
  source            = "../../modules/lambda"
  project           = "orderflow"
  env               = "staging"
  name              = "publisher"
  s3_bucket         = var.artifact_bucket
  s3_key            = "lambdas/publisher/${var.lambda_version_tag}.zip"
  s3_object_version = var.lambda_version_id != "" ? var.lambda_version_id : null
  source_code_hash  = var.lambda_code_hash
  memory_mb         = 128
  timeout_s         = 30
  bus_arn           = module.bus.bus_arn
  stream_arn        = module.table.stream_arn
  enable_stream     = true
  tracing_mode      = "Active"
  env_vars = {
    BUS_NAME = module.bus.bus_name
  }
}

module "api" {
  source                = "../../modules/api-gw"
  project               = "orderflow"
  env                   = "staging"
  handler_invoke_arn    = module.api_handler.function_arn
  handler_function_name = module.api_handler.function_name
  throttle_rate         = 100
  throttle_burst        = 200
}

module "assets" {
  source  = "../../modules/assets"
  project = "orderflow"
  env     = "staging"
}

module "edge" {
  source                        = "../../modules/edge"
  project                       = "orderflow"
  env                           = "staging"
  api_endpoint                  = module.api.endpoint
  assets_bucket_id              = module.assets.bucket_id
  assets_bucket_arn             = module.assets.bucket_arn
  assets_bucket_regional_domain = module.assets.bucket_regional_domain
  rate_limit_per_5min           = 300
  providers                     = { aws = aws.use1 }
}

module "observability" {
  source     = "../../modules/observability"
  project    = "orderflow"
  env        = "staging"
  api_id     = module.api.api_id
  bus_name   = module.bus.bus_name
  dlq_arn    = module.bus.dlq_arn
  table_name = module.table.table_name
  function_names = [
    module.api_handler.function_name,
    module.inventory.function_name,
    module.notifier.function_name,
    module.publisher.function_name,
  ]
}

output "api_endpoint" { value = module.api.endpoint }
output "edge_domain" { value = module.edge.distribution_domain }
output "notifier_secret_arn" {
  value     = module.notifier.secret_arn
  sensitive = true
}
output "alarm_topic_arn" { value = module.observability.alarm_topic_arn }
