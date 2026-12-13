# Already tracked by the partial deployment. Preserve these addresses and contents.
# Only IAM, CloudWatch, S3 and Secrets Manager metadata are refreshed.
resource "aws_s3_bucket" "uploads" {
  bucket        = "${local.project}-uploads-${local.account_id}"
  force_destroy = false
}

resource "aws_s3_bucket_public_access_block" "uploads" {
  bucket                  = aws_s3_bucket.uploads.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Retain the original secret container. No value is read or written by the fallback.
resource "aws_secretsmanager_secret" "table" {
  name_prefix             = "${local.project}-table-"
  recovery_window_in_days = 0
}

locals {
  functions = {
    api       = "s3:PutObject"
    processor = "s3:GetObject"
  }
}

resource "aws_cloudwatch_log_group" "function" {
  for_each          = local.functions
  name              = "/aws/lambda/${local.project}-${each.key}"
  retention_in_days = 3
}

resource "aws_iam_role" "function" {
  for_each             = local.functions
  name                 = "${local.project}-lambda-${each.key}"
  permissions_boundary = "arn:aws:iam::${local.account_id}:policy/${local.project}-lambda-boundary"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "function" {
  for_each = local.functions
  name     = "documents"
  role     = aws_iam_role.function[each.key].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = each.value
        Resource = "${aws_s3_bucket.uploads.arn}/*"
      },
      {
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = aws_secretsmanager_secret.table.arn
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.function[each.key].arn}:*"
      }
    ]
  })
}
