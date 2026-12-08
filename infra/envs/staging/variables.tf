variable "region" {
  type    = string
  default = "ap-south-1"
}
variable "artifact_bucket" {
  type        = string
  description = "Versioned S3 bucket holding Lambda zips (created out-of-band)"
}
variable "lambda_version_tag" {
  type        = string
  description = "Release tag, e.g. v20261208.a3b6459 (staging tracks newest)"
  default     = "v20261208.staging"
}
variable "lambda_version_id" {
  type    = string
  default = ""
}
variable "lambda_code_hash" {
  type    = string
  default = ""
}
