variable "project" { type = string }
variable "env" { type = string }
variable "handler_invoke_arn" { type = string }
variable "handler_function_name" { type = string }
variable "throttle_rate" {
  type    = number
  default = 100
}
variable "throttle_burst" {
  type    = number
  default = 200
}
variable "tags" {
  type    = map(string)
  default = {}
}
