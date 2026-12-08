variable "project" { type = string }
variable "github_org" { type = string }
variable "github_repo" { type = string }
variable "tags" {
  type    = map(string)
  default = {}
}
