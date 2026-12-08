variable "project" { type = string }
variable "env" { type = string }
variable "api_endpoint" { type = string }
variable "rate_limit_per_5min" {
  type    = number
  default = 300
}
variable "tags" {
  type    = map(string)
  default = {}
}
