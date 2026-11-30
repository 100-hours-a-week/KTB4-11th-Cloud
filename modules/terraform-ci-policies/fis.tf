data "aws_iam_policy_document" "terraform_ci_write_fis" {
  dynamic "statement" {
    for_each = var.fis_resource_arns == null ? [] : [var.fis_resource_arns]
    content {
      sid    = "ManageFisTemplatesOnly"
      effect = "Allow"
      actions = [
        "fis:CreateExperimentTemplate", "fis:UpdateExperimentTemplate",
        "fis:DeleteExperimentTemplate", "fis:TagResource", "fis:UntagResource",
      ]
      resources = [statement.value.templates, statement.value.actions]
    }
  }

  dynamic "statement" {
    for_each = var.fis_resource_arns == null ? [] : [var.fis_resource_arns]
    content {
      sid       = "PassExperimentRolesToFis"
      effect    = "Allow"
      actions   = ["iam:PassRole"]
      resources = statement.value.roles
      condition {
        test     = "StringEquals"
        variable = "iam:PassedToService"
        values   = ["fis.amazonaws.com"]
      }
    }
  }

  dynamic "statement" {
    for_each = var.fis_resource_arns == null ? [] : [var.resource_arns.db_fis_preflight_document]
    content {
      sid    = "ManageDbFisPreflightDocumentInSeoul"
      effect = "Allow"
      actions = [
        "ssm:CreateDocument",
        "ssm:DeleteDocument",
        "ssm:DescribeDocument",
        "ssm:GetDocument",
        "ssm:ListDocumentVersions",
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
