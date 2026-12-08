variable "project" { type = string }
variable "env" { type = string }
variable "api_id" { type = string }
variable "bus_name" { type = string }
variable "dlq_arn" { type = string }
variable "function_names" {
  type = list(string)
}
variable "table_name" { type = string }
variable "waf_metric" {
  type    = string
  default = ""
}
variable "tags" {
  type    = map(string)
  default = {}
}
