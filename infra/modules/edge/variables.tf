variable "project" { type = string }
variable "env" { type = string }
variable "api_endpoint" { type = string }
variable "assets_bucket_id" { type = string }
variable "assets_bucket_arn" { type = string }
variable "assets_bucket_regional_domain" { type = string }
variable "rate_limit_per_5min" {
  type    = number
  default = 300
}
variable "tags" {
  type    = map(string)
  default = {}
}
