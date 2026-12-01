terraform {
  required_version = ">= 1.11.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "deployment_profile" {
  type        = string
  default     = null
  description = "AWS profile used when this FIS root is operated locally."
}

provider "aws" {
  region              = "ap-northeast-2"
  profile             = var.deployment_profile
  allowed_account_ids = ["250832562715"]

  default_tags {
    tags = {
      Project     = "stockspoon"
      Environment = "prod"
      Scope       = "db-fis01"
      ManagedBy   = "Terraform"
    }
  }
}

data "aws_partition" "current" {}

data "terraform_remote_state" "app" {
  backend = "s3"

  config = {
    bucket = "stockspoon-terraform-state-v1"
    key    = "app-server/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

data "terraform_remote_state" "ecs" {
  backend = "s3"

  config = {
    bucket = "stockspoon-terraform-state-v2"
    key    = "ecs/terraform.tfstate"
    region = "ap-northeast-2"
  }
}

data "aws_ebs_volume" "primary_root" {
  filter {
    name   = "volume-id"
    values = [data.terraform_remote_state.app.outputs.db_migration_host.root_volume_id]
  }
}

locals {
  account_id = "250832562715"
  region     = "ap-northeast-2"

  primary = data.terraform_remote_state.app.outputs.db_migration_host
  replica = data.terraform_remote_state.app.outputs.db_private_replica_host

  primary_instance_arn = "arn:${data.aws_partition.current.partition}:ec2:${local.region}:${local.account_id}:instance/${local.primary.instance_id}"
  replica_instance_arn = "arn:${data.aws_partition.current.partition}:ec2:${local.region}:${local.account_id}:instance/${local.replica.instance_id}"

  stop_alarm_arns = [
    data.terraform_remote_state.ecs.outputs.ecs_fault_stop_alarm_arns["backend-errors"],
  ]

  repman_api_url = "https://${data.terraform_remote_state.ecs.outputs.repman.dns_name}:${data.terraform_remote_state.ecs.outputs.repman.api_port}"
  proxysql_host  = data.terraform_remote_state.ecs.outputs.proxysql_fargate.dns_name

  preflight_document_arn = "arn:${data.aws_partition.current.partition}:ssm:${local.region}:${local.account_id}:document/${aws_ssm_document.db_preflight.name}"
  fis_experiment_arn     = "arn:${data.aws_partition.current.partition}:fis:${local.region}:${local.account_id}:experiment/*"
}

resource "aws_iam_role" "fis" {
  name = "stockspoon-db-fis01"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "fis.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = local.account_id }
        ArnLike      = { "aws:SourceArn" = local.fis_experiment_arn }
      }
    }]
  })
}

resource "aws_iam_role_policy" "fis" {
  name = "stockspoon-db-fis01-execution"
  role = aws_iam_role.fis.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "StopAndRestartOnlyTheVerifiedPrimary"
        Effect   = "Allow"
        Action   = ["ec2:StopInstances", "ec2:StartInstances"]
        Resource = local.primary_instance_arn
      },
      {
        Sid      = "DescribeInstancesForTimedRestart"
        Effect   = "Allow"
        Action   = ["ec2:DescribeInstances"]
        Resource = "*"
        Condition = {
          StringEquals = {
            "aws:RequestedRegion" = local.region
          }
        }
      },
      {
        Sid      = "CreateEbsRestartGrantForThePrimaryRootVolume"
        Effect   = "Allow"
        Action   = ["kms:CreateGrant"]
        Resource = data.aws_ebs_volume.primary_root.kms_key_id
        Condition = {
          Bool = { "kms:GrantIsForAWSResource" = "true" }
        }
      },
      {
        Sid      = "ReadStopAlarms"
        Effect   = "Allow"
        Action   = ["cloudwatch:DescribeAlarms"]
        Resource = "*"
      },
      {
        Sid    = "RunPreflightOnOnlyTheTwoDatabaseHosts"
        Effect = "Allow"
        Action = ["ssm:SendCommand"]
        Resource = [
          local.primary_instance_arn,
          local.replica_instance_arn,
          local.preflight_document_arn,
        ]
      },
      {
        Sid      = "TrackAndCancelPreflightCommands"
        Effect   = "Allow"
        Action   = ["ssm:ListCommands"]
        Resource = "*"
      },
      {
        Sid      = "CancelOnlyFISPreflightCommands"
        Effect   = "Allow"
        Action   = ["ssm:CancelCommand"]
        Resource = "arn:${data.aws_partition.current.partition}:ssm:${local.region}:${local.account_id}:command/*"
      },
      {
        # FIS configures vended log delivery using the experiment role.
        # These APIs do not support restricting Resource to a log-group ARN.
        Sid    = "ConfigureExperimentLogDelivery"
        Effect = "Allow"
        Action = [
          "logs:CreateLogDelivery",
          "logs:PutResourcePolicy",
          "logs:DescribeResourcePolicies",
          "logs:DescribeLogGroups",
        ]
        Resource = "*"
      },
    ]
  })
}

resource "aws_ssm_document" "db_preflight" {
  name            = "stockspoon-db-fis01-preflight"
  document_type   = "Command"
  document_format = "JSON"
  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Fail-closed preflight for the StockSpoon MySQL Primary EC2 FIS experiment"
    parameters = {
      Role = {
        type          = "String"
        allowedValues = ["primary", "replica"]
      }
      ExpectedServerId = {
        type           = "String"
        allowedPattern = "^(104|105)$"
      }
      MySQLContainerName = {
        type           = "String"
        allowedPattern = "^[A-Za-z0-9_.-]+$"
      }
      PrimaryPrivateIp = {
        type           = "String"
        allowedPattern = "^10\\.[0-9]+\\.[0-9]+\\.[0-9]+$"
      }
      RepmanApiUrl = {
        type           = "String"
        allowedPattern = "^https://[A-Za-z0-9.-]+:[0-9]+$"
      }
      ProxySQLHost = {
        type           = "String"
        allowedPattern = "^[A-Za-z0-9.-]+$"
      }
      AwsRegion = {
        type          = "String"
        allowedValues = ["ap-northeast-2"]
      }
    }
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "verifyDatabaseReadiness"
      inputs = {
        timeoutSeconds = "180"
        runCommand = [join("\n", [
          "bash -s <<'DB_FIS_PREFLIGHT'",
          file("${path.module}/preflight.sh"),
          "DB_FIS_PREFLIGHT",
        ])]
      }
    }]
  })

  tags = { Name = "stockspoon-db-fis01-preflight" }
}

resource "aws_cloudwatch_log_group" "fis" {
  name              = "/aws/vendedlogs/fis/stockspoon-db-fis01"
  retention_in_days = 30
}

# This resource defines a manually started template. It does not start an experiment.
resource "aws_fis_experiment_template" "primary_stop" {
  description = "DB-FIS-01: fail-closed preflight, stop one Primary EC2 for 10 minutes, then auto-start"
  role_arn    = aws_iam_role.fis.arn

  log_configuration {
    log_schema_version = 2
    cloudwatch_logs_configuration {
      log_group_arn = "${aws_cloudwatch_log_group.fis.arn}:*"
    }
  }

  experiment_options {
    account_targeting            = "single-account"
    empty_target_resolution_mode = "fail"
  }

  dynamic "stop_condition" {
    for_each = local.stop_alarm_arns
    content {
      source = "aws:cloudwatch:alarm"
      value  = stop_condition.value
    }
  }

  target {
    name           = "PrimaryDb"
    resource_type  = "aws:ec2:instance"
    resource_arns  = [local.primary_instance_arn]
    selection_mode = "ALL"
  }

  target {
    name           = "ReplicaDb"
    resource_type  = "aws:ec2:instance"
    resource_arns  = [local.replica_instance_arn]
    selection_mode = "ALL"
  }

  action {
    name      = "AssertServiceAlarmsHealthy"
    action_id = "aws:cloudwatch:assert-alarm-state"

    parameter {
      key   = "alarmArns"
      value = join(",", local.stop_alarm_arns)
    }
    parameter {
      key   = "alarmStates"
      value = "OK"
    }
  }

  action {
    name        = "CheckPrimaryRepmanAndProxySQL"
    action_id   = "aws:ssm:send-command"
    start_after = ["AssertServiceAlarmsHealthy"]

    parameter {
      key   = "documentArn"
      value = aws_ssm_document.db_preflight.arn
    }
    parameter {
      key = "documentParameters"
      value = jsonencode({
        Role               = "primary"
        ExpectedServerId   = "104"
        MySQLContainerName = "migration-mysql-seed-20261019"
        PrimaryPrivateIp   = local.primary.private_ip
        RepmanApiUrl       = local.repman_api_url
        ProxySQLHost       = local.proxysql_host
        AwsRegion          = local.region
      })
    }
    parameter {
      key   = "duration"
      value = "PT3M"
    }
    target {
      key   = "Instances"
      value = "PrimaryDb"
    }
  }

  action {
    name        = "CheckReplicaHealthy"
    action_id   = "aws:ssm:send-command"
    start_after = ["AssertServiceAlarmsHealthy"]

    parameter {
      key   = "documentArn"
      value = aws_ssm_document.db_preflight.arn
    }
    parameter {
      key = "documentParameters"
      value = jsonencode({
        Role               = "replica"
        ExpectedServerId   = "105"
        MySQLContainerName = "stockspoon-private-db-replica"
        PrimaryPrivateIp   = local.primary.private_ip
        RepmanApiUrl       = local.repman_api_url
        ProxySQLHost       = local.proxysql_host
        AwsRegion          = local.region
      })
    }
    parameter {
      key   = "duration"
      value = "PT3M"
    }
    target {
      key   = "Instances"
      value = "ReplicaDb"
    }
  }

  action {
    name      = "StopPrimaryForTenMinutes"
    action_id = "aws:ec2:stop-instances"
    start_after = [
      "AssertServiceAlarmsHealthy",
      "CheckPrimaryRepmanAndProxySQL",
      "CheckReplicaHealthy",
    ]

    parameter {
      key   = "startInstancesAfterDuration"
      value = "PT10M"
    }
    target {
      key   = "Instances"
      value = "PrimaryDb"
    }
  }

  # This parallel wait produces an explicit 10-minute start/end marker in the
  # FIS action timeline. EC2's own stop/start lifecycle remains the exact host timeline.
  action {
    name      = "RecordTenMinuteFaultWindow"
    action_id = "aws:fis:wait"
    start_after = [
      "AssertServiceAlarmsHealthy",
      "CheckPrimaryRepmanAndProxySQL",
      "CheckReplicaHealthy",
    ]

    parameter {
      key   = "duration"
      value = "PT10M"
    }
  }

  tags = { Name = "stockspoon-db-fis01-primary-stop" }

  depends_on = [
    aws_iam_role_policy.fis,
    aws_ssm_document.db_preflight,
    aws_cloudwatch_log_group.fis,
  ]
}

output "template_id" {
  value = aws_fis_experiment_template.primary_stop.id
}

output "primary_instance_id" {
  value = local.primary.instance_id
}

output "replica_instance_id" {
  value = local.replica.instance_id
}

output "stop_alarm_arns" {
  value = local.stop_alarm_arns
}

output "experiment_log_group_name" {
  value = aws_cloudwatch_log_group.fis.name
}
