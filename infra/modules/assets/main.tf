# Static assets bucket (product images): private, CloudFront OAC only.
# The bucket policy lives in the edge module (needs the distribution ARN).

resource "aws_s3_bucket" "assets" {
  bucket = "${var.project}-assets-${var.env}"
  tags   = merge(var.tags, { Project = var.project, Env = var.env })
}

resource "aws_s3_bucket_versioning" "assets" {
  bucket = aws_s3_bucket.assets.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_public_access_block" "assets" {
  bucket                  = aws_s3_bucket.assets.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
