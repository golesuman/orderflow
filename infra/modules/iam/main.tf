# CI deploy identity: GitHub OIDC, no static keys.
# env/ applies assume this role; humans use SSO locally.

resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
  tags            = merge(var.tags, { Project = var.project })
}

resource "aws_iam_role" "deployer" {
  name = "${var.project}-gha-deployer"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = { "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com" }
        StringLike   = { "token.actions.githubusercontent.com:sub" = "repo:${var.github_org}/${var.github_repo}:*" }
      }
    }]
  })
  tags = merge(var.tags, { Project = var.project })
}

# Demo-scoped deploy permissions (tighten Resource to ARNs for prod).
resource "aws_iam_role_policy" "deployer" {
  name = "${var.project}-deployer"
  role = aws_iam_role.deployer.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "apigateway:*", "lambda:*", "events:*", "dynamodb:*",
        "sqs:*", "wafv2:*", "cloudfront:*", "logs:*",
        "cloudwatch:*", "iam:PassRole", "secretsmanager:CreateSecret",
        "secretsmanager:TagResource", "s3:GetObject", "s3:PutObject",
        "s3:ListBucket"
      ]
      Resource = "*"
    }]
  })
}
