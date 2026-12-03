data "aws_iam_policy_document" "terraform_ci_write_identity" {
  statement {
    sid    = "ManageTerraformServiceRolesAndPolicies"
    effect = "Allow"
    actions = [
      "iam:AddRoleToInstanceProfile",
      "iam:AttachRolePolicy",
      "iam:CreateInstanceProfile",
      "iam:CreatePolicy",
      "iam:CreatePolicyVersion",
      "iam:CreateRole",
      "iam:DeleteInstanceProfile",
      "iam:DeletePolicy",
      "iam:DeletePolicyVersion",
      "iam:DeleteRole",
      "iam:DeleteRolePolicy",
      "iam:DetachRolePolicy",
      "iam:PutRolePolicy",
      "iam:RemoveRoleFromInstanceProfile",
      "iam:SetDefaultPolicyVersion",
      "iam:TagInstanceProfile",
      "iam:TagPolicy",
      "iam:TagRole",
      "iam:UntagInstanceProfile",
      "iam:UntagPolicy",
      "iam:UntagRole",
      "iam:UpdateAssumeRolePolicy",
      "iam:UpdateRole",
      "iam:UpdateRoleDescription",
    ]
    resources = var.resource_arns.iam_resources
  }

  statement {
    sid    = "ManageExistingAccountUsersAndGroups"
    effect = "Allow"
    actions = [
      "iam:AddUserToGroup",
      "iam:AttachGroupPolicy",
      "iam:AttachUserPolicy",
      "iam:CreateGroup",
      "iam:CreateUser",
      "iam:DeleteGroup",
      "iam:DeleteGroupPolicy",
      "iam:DeleteUser",
      "iam:DetachGroupPolicy",
      "iam:DetachUserPolicy",
      "iam:PutGroupPolicy",
      "iam:RemoveUserFromGroup",
      "iam:TagUser",
      "iam:UntagUser",
      "iam:UpdateGroup",
      "iam:UpdateUser",
    ]
    resources = var.resource_arns.iam_accounts
  }

  statement {
    sid    = "ManageAiServerReadOnlySsmDocument"
    effect = "Allow"
    actions = [
      "ssm:AddTagsToResource",
      "ssm:CreateDocument",
      "ssm:DeleteDocument",
      "ssm:DescribeDocument",
      "ssm:GetDocument",
      "ssm:ListDocumentVersions",
      "ssm:ListTagsForResource",
      "ssm:RemoveTagsFromResource",
      "ssm:UpdateDocument",
      "ssm:UpdateDocumentDefaultVersion",
    ]
    resources = var.resource_arns.ssm_documents
  }

  # 읽기 정책 내용은 수정하지 않고 오래된 비기본 버전만 정리한다.
  statement {
    sid       = "PruneTerraformReadPolicyVersions"
    effect    = "Allow"
    actions   = ["iam:DeletePolicyVersion"]
    resources = [var.resource_arns.terraform_read_policy]
  }

  # Terraform updates this exact managed policy by creating a new version.
  statement {
    sid       = "UpdateTerraformReadPolicyVersion"
    effect    = "Allow"
    actions   = ["iam:CreatePolicyVersion"]
    resources = [var.resource_arns.terraform_read_policy]
  }

  statement {
    sid       = "PruneTerraformStateAccessPolicyVersions"
    effect    = "Allow"
    actions   = ["iam:DeletePolicyVersion"]
    resources = [var.resource_arns.terraform_state_access_policy]
  }

  statement {
    sid       = "UpdateTerraformStateAccessPolicyVersion"
    effect    = "Allow"
    actions   = ["iam:CreatePolicyVersion"]
    resources = [var.resource_arns.terraform_state_access_policy]
  }

  statement {
    sid       = "PassStockspoonRolesToTerraformManagedServices"
    effect    = "Allow"
    actions   = ["iam:PassRole"]
    resources = var.resource_arns.pass_roles

    condition {
      test     = "StringLike"
      variable = "iam:PassedToService"
      values = [
        "ec2.amazonaws.com",
        "ecs-tasks.amazonaws.com",
        "lambda.amazonaws.com",
      ]
    }
  }

  statement {
    sid       = "CreateElastiCacheServiceLinkedRole"
    effect    = "Allow"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["elasticache.amazonaws.com"]
    }
  }

  statement {
    sid       = "CreateElasticLoadBalancingServiceLinkedRole"
    effect    = "Allow"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["elasticloadbalancing.amazonaws.com"]
    }
  }

  statement {
    sid       = "CreateEcsAndAutoScalingServiceLinkedRoles"
    effect    = "Allow"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values = [
        "autoscaling.amazonaws.com",
        "ecs.amazonaws.com",
        "ecs.application-autoscaling.amazonaws.com",
      ]
    }
  }

  # EFS creates this service-linked role when the first mount target is created.
  statement {
    sid       = "CreateEfsServiceLinkedRole"
    effect    = "Allow"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["elasticfilesystem.amazonaws.com"]
    }
  }
}
