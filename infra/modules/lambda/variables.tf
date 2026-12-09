variable "project" { type = string }
variable "env" { type = string }
variable "name" { type = string }
variable "s3_bucket" { type = string }
variable "s3_key" { type = string }
variable "s3_object_version" {
  type    = string
  default = null
}
variable "source_code_hash" {
  type    = string
  default = ""
}
variable "handler" {
  type    = string
  default = "app.handler"
}
variable "memory_mb" {
  type    = number
  default = 256
}
variable "timeout_s" {
  type    = number
  default = 10
}
variable "tracing_mode" {
  type    = string
  default = "PassThrough"
  validation {
    condition     = contains(["PassThrough", "Active"], var.tracing_mode)
    error_message = "tracing_mode must be PassThrough or Active."
  }
}
variable "reserved_concurrency" {
  type    = number
  default = -1
}
variable "env_vars" {
  type    = map(string)
  default = {}
}
variable "table_arn" {
  type    = string
  default = ""
}
variable "bus_arn" {
  type    = string
  default = ""
}
variable "stream_arn" {
  type    = string
  default = ""
}
variable "enable_stream" {
  type    = bool
  default = false
}
variable "allow_eventbridge_invoke" {
  type    = bool
  default = false
}
variable "create_secret" {
  type    = bool
  default = false
}
variable "secret_name_suffix" {
  type    = string
  default = "config"
}
variable "tags" {
  type    = map(string)
  default = {}
}
