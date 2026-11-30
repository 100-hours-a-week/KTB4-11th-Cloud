# Separate policy keeps the existing application policy below IAM's 6144-character limit.
data "aws_iam_policy_document" "terraform_ci_write_edge" {
  statement {
    sid    = "ManageProfileImageBucket"
    effect = "Allow"
    actions = [
      "s3:CreateBucket",
      "s3:PutBucketPolicy",
      "s3:PutBucketCORS",
      "s3:PutBucketOwnershipControls",
      "s3:PutBucketPublicAccessBlock",
      "s3:PutBucketTagging",
      "s3:PutEncryptionConfiguration",
    ]
    resources = [var.resource_arns.profile_images]
  }

  statement {
    sid    = "ManageFrontendAssetBucket"
    effect = "Allow"
    actions = [
      "s3:CreateBucket", "s3:DeleteBucket", "s3:DeleteBucketPolicy",
      "s3:PutBucketPolicy", "s3:PutBucketOwnershipControls",
      "s3:PutBucketPublicAccessBlock", "s3:PutBucketTagging",
      "s3:PutBucketVersioning", "s3:PutEncryptionConfiguration",
      "s3:PutLifecycleConfiguration",
    ]
    resources = [var.resource_arns.frontend_assets]
  }

  statement {
    sid       = "CreateTaggedFrontendDistribution"
    effect    = "Allow"
    actions   = ["cloudfront:CreateDistributionWithTags"]
    resources = [var.resource_arns.cloudfront_distributions]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Project"
      values   = ["stockspoon"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Environment"
      values   = ["v2-prod"]
    }
  }

  statement {
    sid       = "ManageFrontendDistribution"
    effect    = "Allow"
    actions   = ["cloudfront:UpdateDistribution", "cloudfront:DeleteDistribution", "cloudfront:TagResource", "cloudfront:UntagResource"]
    resources = [var.resource_arns.cloudfront_distributions]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = ["stockspoon"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Environment"
      values   = ["v2-prod"]
    }
  }

  # OAC APIs do not support resource-level IAM authorization.
  statement {
    sid       = "ManageOriginAccessControl"
    effect    = "Allow"
    actions   = ["cloudfront:CreateOriginAccessControl", "cloudfront:UpdateOriginAccessControl", "cloudfront:DeleteOriginAccessControl"]
    resources = ["*"]
  }

  statement {
    sid    = "ManageEdgeCertificatesInVirginia"
    effect = "Allow"
    actions = [
      "acm:RequestCertificate", "acm:DeleteCertificate", "acm:AddTagsToCertificate",
      "acm:RemoveTagsFromCertificate", "acm:UpdateCertificateOptions",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = ["us-east-1"]
    }
  }

  dynamic "statement" {
    for_each = var.fis_resource_arns == null ? [] : [var.resource_arns.db_fis_preflight_document]
    content {
      sid    = "ManageDbFisPreflightDocumentInSeoul"
      effect = "Allow"
      actions = [
        "ssm:AddTagsToResource",
        "ssm:CreateDocument",
        "ssm:DeleteDocument",
        "ssm:DescribeDocument",
        "ssm:DescribeDocumentPermission",
        "ssm:GetDocument",
        "ssm:RemoveTagsFromResource",
        "ssm:UpdateDocument",
        "ssm:UpdateDocumentDefaultVersion",
      ]
      resources = [statement.value]

      condition {
        test     = "StringEquals"
        variable = "aws:RequestedRegion"
        values   = ["ap-northeast-2"]
      }
    }
  }
}

# CloudFront WAF ACLs are managed in us-east-1. Keep writes scoped to this ACL.
data "aws_iam_policy_document" "terraform_ci_write_api_waf" {
  statement {
    sid = "ManageApiRateLimitAcl"
    actions = [
      "wafv2:CreateWebACL", "wafv2:UpdateWebACL", "wafv2:DeleteWebACL",
      "wafv2:TagResource", "wafv2:UntagResource",
      "wafv2:PutLoggingConfiguration", "wafv2:DeleteLoggingConfiguration",
    ]
    resources = ["arn:aws:wafv2:us-east-1:${split(":", var.resource_arns.cloudfront_distributions)[4]}:global/webacl/stockspoon-api-rate-limit/*"]
  }
  # CloudFront WAF ACL 업데이트 시 연결된 관리형 규칙 그룹도 권한 검사 대상이다.
  statement {
    sid       = "UpdateApiAclWithManagedRuleSets"
    actions   = ["wafv2:UpdateWebACL"]
    resources = ["arn:aws:wafv2:us-east-1:${split(":", var.resource_arns.cloudfront_distributions)[4]}:global/managedruleset/*/*"]
  }
  statement {
    sid = "ManageApiWafLogGroup"
    actions = [
      "logs:CreateLogGroup", "logs:DeleteLogGroup", "logs:PutRetentionPolicy",
      "logs:DeleteRetentionPolicy", "logs:TagResource", "logs:UntagResource",
    ]
    resources = ["arn:aws:logs:us-east-1:${split(":", var.resource_arns.cloudfront_distributions)[4]}:log-group:aws-waf-logs-stockspoon-api-rate-limit:*"]
  }
  # CloudWatch log delivery APIs do not support log-group resource scoping.
  statement {
    sid = "ConfigureWafLogDeliveryInVirginia"
    actions = [
      "logs:CreateLogDelivery", "logs:UpdateLogDelivery", "logs:DeleteLogDelivery",
      "logs:PutResourcePolicy",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = ["us-east-1"]
    }
  }
}
