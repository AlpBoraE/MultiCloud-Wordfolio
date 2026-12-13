# The two functions share the same small source bundle, but have separate roles.
data "archive_file" "backend" {
  type        = "zip"
  output_path = "${path.module}/.terraform/backend.zip"
  dynamic "source" {
    for_each = fileset("${path.module}/../../backend", "*.mjs")
    content {
      filename = source.value
      content  = file("${path.module}/../../backend/${source.value}")
    }
  }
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

resource "aws_lambda_function" "function" {
  for_each         = local.functions
  function_name    = "${local.project}-${each.key}"
  role             = aws_iam_role.function[each.key].arn
  runtime          = "nodejs22.x"
  handler          = "${each.key}.handler"
  filename         = data.archive_file.backend.output_path
  source_code_hash = data.archive_file.backend.output_base64sha256
  timeout          = 20
  memory_size      = 256

  environment {
    variables = {
      BUCKET_NAME      = aws_s3_bucket.uploads.id
      TABLE_URL        = "${trimsuffix(var.cloud.table_endpoint, "/")}/${azurerm_storage_table.documents.name}"
      TABLE_SECRET_ARN = aws_secretsmanager_secret.table.arn
    }
  }
  depends_on = [aws_iam_role_policy.function]
}

resource "aws_lambda_permission" "uploads" {
  action         = "lambda:InvokeFunction"
  function_name  = aws_lambda_function.function["processor"].function_name
  principal      = "s3.amazonaws.com"
  source_arn     = aws_s3_bucket.uploads.arn
  source_account = local.account_id
}

resource "aws_s3_bucket_notification" "uploads" {
  bucket = aws_s3_bucket.uploads.id
  lambda_function {
    lambda_function_arn = aws_lambda_function.function["processor"].arn
    events              = ["s3:ObjectCreated:*"]
  }
  depends_on = [aws_lambda_permission.uploads]
}
