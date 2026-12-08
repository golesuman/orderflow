# Edge: CloudFront + WAF (CLOUDFRONT scope) in front of regional API,
# plus an S3 origin for edge-cached product images (/assets/*).
# Shield Standard is automatic at the edge ($0). Shield Advanced out of scope.
# POSTs are never cached — edge is absorb + filter, not accelerate.
resource "aws_cloudfront_origin_access_control" "assets" {
  name                              = "${var.project}-assets-${var.env}"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# https://xxx.execute-api.region.amazonaws.com
resource "aws_wafv2_web_acl" "edge" {
  # CLOUDFRONT-scope ACLs must live in us-east-1: document via provider alias.
  name  = "${var.project}-edge-${var.env}"
  scope = "CLOUDFRONT"

  default_action {
    allow {}
  }

  rule {
    name     = "common"
    priority = 10
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }
    visibility_config {
      sampled_requests_enabled   = true
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.project}-common-${var.env}"
    }
  }

  rule {
    name     = "bad-inputs"
    priority = 20
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesKnownBadInputsRuleSet"
        vendor_name = "AWS"
      }
    }
    visibility_config {
      sampled_requests_enabled   = true
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.project}-badinputs-${var.env}"
    }
  }

  rule {
    name     = "post-orders-rate"
    priority = 30
    action {
      block {}
    }
    statement {
      rate_based_statement {
        limit              = var.rate_limit_per_5min
        aggregate_key_type = "IP"
        scope_down_statement {
          byte_match_statement {
            search_string = "/orders"
            field_to_match {
              uri_path {}
            }
            positional_constraint = "STARTS_WITH"
            text_transformation {
              priority = 0
              type     = "NONE"
            }
          }
        }
      }
    }
    visibility_config {
      sampled_requests_enabled   = true
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.project}-ratelimit-${var.env}"
    }
  }

  visibility_config {
    sampled_requests_enabled   = true
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.project}-edge-${var.env}"
  }

  tags = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_cloudfront_distribution" "api" {
  enabled = true
  origin {
    domain_name = replace(var.api_endpoint, "https://", "")
    origin_id   = "apigw"
    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }
  }
  origin {
    domain_name              = var.assets_bucket_regional_domain
    origin_id                = "assets"
    origin_access_control_id = aws_cloudfront_origin_access_control.assets.id
  }
  default_cache_behavior {
    target_origin_id       = "apigw"
    viewer_protocol_policy = "https-only"
    allowed_methods        = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods         = ["GET", "HEAD"]
    # POST /orders must not cache: forward all, min TTL 0.
    forwarded_values {
      query_string = true
      headers      = ["*"]
      cookies { forward = "all" }
    }
    min_ttl     = 0
    default_ttl = 0
    max_ttl     = 0
  }
  # Static product images: cacheable at the edge, S3 origin via OAC.
  ordered_cache_behavior {
    path_pattern           = "/assets/*"
    target_origin_id       = "assets"
    viewer_protocol_policy = "redirect-to-https"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    compress               = true
    forwarded_values {
      query_string = false
      cookies { forward = "none" }
    }
    min_ttl     = 3600
    default_ttl = 86400
    max_ttl     = 86400
  }
  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }
  viewer_certificate { cloudfront_default_certificate = true }
  web_acl_id = aws_wafv2_web_acl.edge.arn
  tags       = merge(var.tags, { Project = var.project, Env = var.env })
}

# Private bucket, CloudFront OAC only — no public reads.
resource "aws_s3_bucket_policy" "assets" {
  bucket = var.assets_bucket_id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowCloudFrontOAC"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = ["s3:GetObject"]
      Resource  = "${var.assets_bucket_arn}/*"
      Condition = {
        StringEquals = {
          "AWS:SourceArn" = aws_cloudfront_distribution.api.arn
        }
      }
    }]
  })
}
