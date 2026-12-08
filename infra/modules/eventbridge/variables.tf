variable "project" { type = string }
variable "env" { type = string }
variable "inventory_target_arn" { type = string }
variable "notifier_target_arn" { type = string }
variable "tags" {
  type    = map(string)
  default = {}
}
