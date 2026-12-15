data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  partition  = data.aws_partition.current.partition
  region     = var.region
  oidc_host  = "token.actions.githubusercontent.com"

  # Repositories created after 2026-07-15 use the immutable subject format:
  # repo:<owner>@<owner-id>/<repo>@<repo-id>:<context>
  sub_prefix = "repo:${var.github_owner}@${var.github_owner_id}/${var.github_repo}@${var.github_repo_id}"

  # Names of the resources created by infra/app; the deploy role is scoped to them
  name              = "aws-cicd-pipeline"
  service_name      = "aws-cicd-pipeline-api"
  log_group_name    = "/ecs/aws-cicd-pipeline"
  ecr_repo_arn      = "arn:${local.partition}:ecr:${local.region}:${local.account_id}:repository/${local.name}"
  log_group_arn     = "arn:${local.partition}:logs:${local.region}:${local.account_id}:log-group:${local.log_group_name}"
  ecs_prefix        = "arn:${local.partition}:ecs:${local.region}:${local.account_id}"
  elb_prefix        = "arn:${local.partition}:elasticloadbalancing:${local.region}:${local.account_id}"
  ec2_prefix        = "arn:${local.partition}:ec2:${local.region}:${local.account_id}"
  state_bucket      = "arn:${local.partition}:s3:::${var.state_bucket}"
  app_state_key     = "aws-cicd-pipeline/app/terraform.tfstate"
  network_key       = "envs/dev/network/terraform.tfstate"
  oidc_provider_arn = var.create_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
}

# ---------- GitHub OIDC provider (one per account; reused if it already exists) ----------

resource "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 1 : 0

  url            = "https://${local.oidc_host}"
  client_id_list = ["sts.amazonaws.com"]
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 0 : 1

  url = "https://${local.oidc_host}"
}

# ---------- Trust policies ----------

data "aws_iam_policy_document" "trust_plan" {
  statement {
    sid     = "GitHubPullRequests"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = ["${local.sub_prefix}:pull_request"]
    }
  }
}

# Push to main and workflow_dispatch on main both produce the ref:refs/heads/main subject
data "aws_iam_policy_document" "trust_deploy" {
  statement {
    sid     = "GitHubMainBranch"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [local.oidc_provider_arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:aud"
      values   = ["sts.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "${local.oidc_host}:sub"
      values   = ["${local.sub_prefix}:ref:refs/heads/main"]
    }
  }
}

# ---------- Plan role: read-only, scoped to the services infra/app uses ----------

data "aws_iam_policy_document" "plan" {
  statement {
    sid       = "StateList"
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket]
  }

  statement {
    sid     = "StateRead"
    actions = ["s3:GetObject"]
    resources = [
      "${local.state_bucket}/${local.app_state_key}",
      "${local.state_bucket}/${local.network_key}",
    ]
  }

  # plan takes the S3-native lock: write and delete the .tflock object only
  statement {
    sid       = "StateLock"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_bucket}/${local.app_state_key}.tflock"]
  }

  statement {
    sid = "ReadInfraApp"
    actions = [
      "ec2:Describe*",
      "ecr:DescribeRepositories",
      "ecr:DescribeImages",
      "ecr:GetLifecyclePolicy",
      "ecr:GetRepositoryPolicy",
      "ecr:ListTagsForResource",
      "ecs:Describe*",
      "ecs:List*",
      "elasticloadbalancing:Describe*",
      "logs:DescribeLogGroups",
      "logs:ListTagsForResource",
      "logs:ListTagsLogGroup",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "ReadExecutionRole"
    actions   = ["iam:GetRole"]
    resources = [aws_iam_role.execution.arn]
  }
}

resource "aws_iam_role" "plan" {
  name                 = "aws-cicd-plan"
  description          = "GitHub Actions: terraform plan on pull requests (read-only)"
  assume_role_policy   = data.aws_iam_policy_document.trust_plan.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "plan" {
  name   = "aws-cicd-plan"
  role   = aws_iam_role.plan.id
  policy = data.aws_iam_policy_document.plan.json
}

# ---------- Deploy role: apply, image push, ECS deploy and destroy of infra/app ----------

data "aws_iam_policy_document" "deploy" {
  # Terraform state
  statement {
    sid       = "StateList"
    actions   = ["s3:ListBucket"]
    resources = [local.state_bucket]
  }

  statement {
    sid       = "AppStateReadWrite"
    actions   = ["s3:GetObject", "s3:PutObject"]
    resources = ["${local.state_bucket}/${local.app_state_key}"]
  }

  statement {
    sid       = "AppStateLock"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["${local.state_bucket}/${local.app_state_key}.tflock"]
  }

  statement {
    sid       = "NetworkStateRead"
    actions   = ["s3:GetObject"]
    resources = ["${local.state_bucket}/${local.network_key}"]
  }

  # ECR: one repository, including image push
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid = "EcrRepository"
    actions = [
      "ecr:CreateRepository",
      "ecr:DeleteRepository",
      "ecr:DescribeRepositories",
      "ecr:DescribeImages",
      "ecr:ListImages",
      "ecr:BatchDeleteImage",
      "ecr:TagResource",
      "ecr:UntagResource",
      "ecr:ListTagsForResource",
      "ecr:PutLifecyclePolicy",
      "ecr:GetLifecyclePolicy",
      "ecr:DeleteLifecyclePolicy",
      "ecr:PutImageScanningConfiguration",
      "ecr:PutImageTagMutability",
      "ecr:GetRepositoryPolicy",
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
    ]
    resources = [local.ecr_repo_arn]
  }

  # ECS: one cluster, one service, one task definition family
  statement {
    sid = "EcsScoped"
    actions = [
      "ecs:CreateCluster",
      "ecs:DeleteCluster",
      "ecs:DescribeClusters",
      "ecs:UpdateCluster",
      "ecs:UpdateClusterSettings",
      "ecs:PutClusterCapacityProviders",
      "ecs:CreateService",
      "ecs:UpdateService",
      "ecs:DeleteService",
      "ecs:DescribeServices",
      "ecs:RegisterTaskDefinition",
      "ecs:DeleteTaskDefinitions",
      "ecs:ListTasks",
      "ecs:DescribeTasks",
      "ecs:TagResource",
      "ecs:UntagResource",
      "ecs:ListTagsForResource",
    ]
    resources = [
      "${local.ecs_prefix}:cluster/${local.name}",
      "${local.ecs_prefix}:service/${local.name}/${local.service_name}",
      "${local.ecs_prefix}:task-definition/${local.service_name}:*",
      "${local.ecs_prefix}:task/${local.name}/*",
      "${local.ecs_prefix}:container-instance/${local.name}/*",
    ]
  }

  # These ECS actions do not support resource-level permissions
  statement {
    sid = "EcsUnscoped"
    actions = [
      "ecs:DescribeTaskDefinition",
      "ecs:DeregisterTaskDefinition",
      "ecs:ListTaskDefinitions",
    ]
    resources = ["*"]
  }

  # ALB, listener and target group of this project only
  statement {
    sid = "ElbScoped"
    actions = [
      "elasticloadbalancing:Create*",
      "elasticloadbalancing:Delete*",
      "elasticloadbalancing:Modify*",
      "elasticloadbalancing:Set*",
      "elasticloadbalancing:AddTags",
      "elasticloadbalancing:RemoveTags",
    ]
    resources = [
      "${local.elb_prefix}:loadbalancer/app/${local.name}/*",
      "${local.elb_prefix}:listener/app/${local.name}/*",
      "${local.elb_prefix}:listener-rule/app/${local.name}/*",
      "${local.elb_prefix}:targetgroup/${local.service_name}/*",
    ]
  }

  statement {
    sid       = "ReadOnlyDescribe"
    actions   = ["ec2:Describe*", "elasticloadbalancing:Describe*", "logs:DescribeLogGroups"]
    resources = ["*"]
  }

  # Security groups: only in the platform dev VPC, only with the project tag
  statement {
    sid       = "SgCreateInPlatformVpc"
    actions   = ["ec2:CreateSecurityGroup"]
    resources = ["${local.ec2_prefix}:vpc/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = ["terraform-aws-platform"]
    }
  }

  statement {
    sid       = "SgCreateTagged"
    actions   = ["ec2:CreateSecurityGroup"]
    resources = ["${local.ec2_prefix}:security-group/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/Project"
      values   = ["aws-cicd-pipeline"]
    }
  }

  statement {
    sid     = "SgTagOnCreate"
    actions = ["ec2:CreateTags"]
    resources = [
      "${local.ec2_prefix}:security-group/*",
      "${local.ec2_prefix}:security-group-rule/*",
    ]

    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["CreateSecurityGroup", "AuthorizeSecurityGroupIngress", "AuthorizeSecurityGroupEgress"]
    }
  }

  statement {
    sid = "SgManageOwn"
    actions = [
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:AuthorizeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupEgress",
      "ec2:ModifySecurityGroupRules",
      "ec2:UpdateSecurityGroupRuleDescriptionsIngress",
      "ec2:UpdateSecurityGroupRuleDescriptionsEgress",
      "ec2:DeleteSecurityGroup",
      "ec2:CreateTags",
      "ec2:DeleteTags",
    ]
    resources = ["${local.ec2_prefix}:security-group/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/Project"
      values   = ["aws-cicd-pipeline"]
    }
  }

  # Rules belong to the tagged groups above; the rule ARN carries no group tag
  statement {
    sid = "SgRules"
    actions = [
      "ec2:AuthorizeSecurityGroupIngress",
      "ec2:AuthorizeSecurityGroupEgress",
      "ec2:RevokeSecurityGroupIngress",
      "ec2:RevokeSecurityGroupEgress",
      "ec2:ModifySecurityGroupRules",
    ]
    resources = ["${local.ec2_prefix}:security-group-rule/*"]
  }

  # Container log group
  statement {
    sid = "LogGroup"
    actions = [
      "logs:CreateLogGroup",
      "logs:DeleteLogGroup",
      "logs:PutRetentionPolicy",
      "logs:DeleteRetentionPolicy",
      "logs:TagResource",
      "logs:UntagResource",
      "logs:ListTagsForResource",
      "logs:TagLogGroup",
      "logs:ListTagsLogGroup",
    ]
    resources = [local.log_group_arn, "${local.log_group_arn}:*"]
  }

  # Task execution role: read it and pass it to ECS tasks, nothing else in IAM
  statement {
    sid       = "ReadExecutionRole"
    actions   = ["iam:GetRole"]
    resources = [aws_iam_role.execution.arn]
  }

  statement {
    sid       = "PassExecutionRole"
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.execution.arn]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }

  # Only needed if the account has never used ECS or ELB before
  statement {
    sid       = "ServiceLinkedRoles"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]

    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["ecs.amazonaws.com", "elasticloadbalancing.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "deploy" {
  name                 = "aws-cicd-deploy"
  description          = "GitHub Actions: apply, build, deploy and destroy from main"
  assume_role_policy   = data.aws_iam_policy_document.trust_deploy.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "deploy" {
  name   = "aws-cicd-deploy"
  role   = aws_iam_role.deploy.id
  policy = data.aws_iam_policy_document.deploy.json
}

# ---------- ECS task execution role: pull from one repo, write to one log group ----------

data "aws_iam_policy_document" "ecs_tasks_trust" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

data "aws_iam_policy_document" "execution" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }

  statement {
    sid       = "EcrPull"
    actions   = ["ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
    resources = [local.ecr_repo_arn]
  }

  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${local.log_group_arn}:*"]
  }
}

resource "aws_iam_role" "execution" {
  name               = "aws-cicd-ecs-execution"
  description        = "ECS task execution role for aws-cicd-pipeline-api"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_trust.json
}

resource "aws_iam_role_policy" "execution" {
  name   = "aws-cicd-ecs-execution"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution.json
}
