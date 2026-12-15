output "oidc_provider_arn" {
  description = "GitHub OIDC provider"
  value       = local.oidc_provider_arn
}

output "plan_role_arn" {
  description = "Role for terraform plan on pull requests (stored as GitHub secret AWS_PLAN_ROLE_ARN)"
  value       = aws_iam_role.plan.arn
}

output "deploy_role_arn" {
  description = "Role for apply, build, deploy and destroy on main (stored as GitHub secret AWS_DEPLOY_ROLE_ARN)"
  value       = aws_iam_role.deploy.arn
}

output "execution_role_name" {
  description = "ECS task execution role, read by infra/app"
  value       = aws_iam_role.execution.name
}

output "github_subject_prefix" {
  description = "OIDC subject claim prefix accepted by the trust policies"
  value       = local.sub_prefix
}
