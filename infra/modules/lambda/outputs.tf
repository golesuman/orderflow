output "function_name" { value = aws_lambda_function.fn.function_name }
output "function_arn" { value = aws_lambda_function.fn.arn }
output "role_arn" { value = aws_iam_role.fn.arn }
output "secret_arn" {
  value = var.create_secret ? aws_secretsmanager_secret.config[0].arn : ""
}
