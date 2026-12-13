resource "aws_iam_openid_connect_provider" "github" {
  count          = var.existing_oidc_provider_arn == null ? 1 : 0
  url            = local.github_issuer
  client_id_list = ["sts.amazonaws.com"]
}

resource "aws_iam_role" "github" {
  for_each = local.subjects
  name     = "${var.project}-github-${each.key}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = "sts:AssumeRoleWithWebIdentity"
      Principal = {
        Federated = var.existing_oidc_provider_arn != null ? var.existing_oidc_provider_arn : aws_iam_openid_connect_provider.github[0].arn
      }
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = each.value
        }
      }
    }]
  })
}

locals {
  account   = data.aws_caller_identity.current.account_id
  state     = "${aws_s3_bucket.state.arn}/app/terraform.tfstate"
  uploads   = "arn:aws:s3:::${var.project}-uploads-${local.account}"
  secret    = "arn:aws:secretsmanager:${var.aws_region}:${local.account}:secret:${var.project}-table-*"
  role      = "arn:aws:iam::${local.account}:role/${var.project}-lambda-*"
  function  = "arn:aws:lambda:${var.aws_region}:${local.account}:function:${var.project}-*"
  log_group = "arn:aws:logs:${var.aws_region}:${local.account}:log-group:/aws/lambda/${var.project}-*"
  gateway   = "arn:aws:apigateway:${var.aws_region}::"
  api_paths = ["${local.gateway}/apis", "${local.gateway}/apis/*", "${local.gateway}/tags/*"]
}

# The deploy role can only create execution roles capped by this policy.
# Each Lambda's narrower inline policy determines its actual access.
resource "aws_iam_policy" "lambda_boundary" {
  name = "${var.project}-lambda-boundary"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject"], Resource = "${local.uploads}/*" },
      { Effect = "Allow", Action = "secretsmanager:GetSecretValue", Resource = local.secret },
      { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = local.log_group }
    ]
  })
}

# A pull request may refresh the application plan and take the Terraform lock.
# Bucket metadata permissions do not grant access to uploaded files.
resource "aws_iam_role_policy" "plan" {
  for_each = local.subjects
  role     = aws_iam_role.github[each.key].id
  name     = "plan"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "s3:ListBucket", Resource = aws_s3_bucket.state.arn },
      { Effect = "Allow", Action = "s3:GetObject", Resource = local.state },
      { Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"], Resource = "${local.state}.tflock" },
      { Effect = "Allow", Action = ["s3:Get*", "s3:ListBucket", "s3:ListTagsForResource"], Resource = local.uploads },
      { Effect = "Allow", Action = ["secretsmanager:DescribeSecret", "secretsmanager:GetResourcePolicy"], Resource = local.secret },
      { Effect = "Allow", Action = ["lambda:Get*", "lambda:List*"], Resource = local.function },
      { Effect = "Allow", Action = ["logs:ListTagsForResource", "logs:ListTagsLogGroup"], Resource = local.log_group },
      { Effect = "Allow", Action = "logs:DescribeLogGroups", Resource = "*" },
      { Effect = "Allow", Action = "apigateway:GET", Resource = local.api_paths },
      {
        Effect   = "Allow"
        Action   = ["iam:GetRole", "iam:GetRolePolicy", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies", "iam:ListInstanceProfilesForRole"]
        Resource = local.role
      }
    ]
  })
}

resource "aws_iam_role_policy" "deploy" {
  role = aws_iam_role.github["deploy"].id
  name = "deploy"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "s3:PutObject", Resource = local.state },
      {
        Effect = "Allow"
        Action = [
          "s3:CreateBucket", "s3:DeleteBucket", "s3:PutBucketPublicAccessBlock", "s3:PutBucketNotification",
          "s3:PutBucketTagging", "s3:TagResource", "s3:UntagResource", "s3:ListBucketVersions"
        ]
        Resource = local.uploads
      },
      { Effect = "Allow", Action = ["s3:DeleteObject", "s3:DeleteObjectVersion"], Resource = "${local.uploads}/*" },
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:CreateSecret", "secretsmanager:PutSecretValue", "secretsmanager:UpdateSecret",
          "secretsmanager:DeleteSecret", "secretsmanager:TagResource", "secretsmanager:UntagResource"
        ]
        Resource = local.secret
      },
      {
        Effect = "Allow"
        Action = [
          "lambda:CreateFunction", "lambda:DeleteFunction", "lambda:UpdateFunctionCode", "lambda:UpdateFunctionConfiguration",
          "lambda:AddPermission", "lambda:RemovePermission", "lambda:TagResource", "lambda:UntagResource"
        ]
        Resource = local.function
      },
      {
        Effect = "Allow"
        Action = [
          "logs:CreateLogGroup", "logs:DeleteLogGroup", "logs:PutRetentionPolicy", "logs:DeleteRetentionPolicy",
          "logs:TagResource", "logs:UntagResource"
        ]
        Resource = local.log_group
      },
      {
        Effect   = "Allow"
        Action   = ["apigateway:POST", "apigateway:PUT", "apigateway:PATCH", "apigateway:DELETE"]
        Resource = local.api_paths
      },
      # API Gateway creates its service-linked role on the first API in a new account.
      {
        Effect    = "Allow"
        Action    = "iam:CreateServiceLinkedRole"
        Resource  = "arn:aws:iam::${local.account}:role/aws-service-role/ops.apigateway.amazonaws.com/AWSServiceRoleForAPIGateway"
        Condition = { StringEquals = { "iam:AWSServiceName" = "ops.apigateway.amazonaws.com" } }
      },
      {
        Effect    = "Allow"
        Action    = ["iam:CreateRole", "iam:PutRolePolicy", "iam:UpdateAssumeRolePolicy"]
        Resource  = local.role
        Condition = { ArnEquals = { "iam:PermissionsBoundary" = aws_iam_policy.lambda_boundary.arn } }
      },
      {
        Effect   = "Allow"
        Action   = ["iam:DeleteRole", "iam:TagRole", "iam:UntagRole", "iam:DeleteRolePolicy"]
        Resource = local.role
      },
      {
        Effect    = "Allow"
        Action    = "iam:PassRole"
        Resource  = local.role
        Condition = { StringEquals = { "iam:PassedToService" = "lambda.amazonaws.com" } }
      }
    ]
  })
}
