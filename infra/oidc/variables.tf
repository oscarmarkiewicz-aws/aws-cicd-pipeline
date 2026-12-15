variable "region" {
  description = "AWS region of the app stack"
  type        = string
  default     = "eu-west-3"
}

variable "state_bucket" {
  description = "Shared Terraform state bucket (passed with -var, not stored in the repo)"
  type        = string
}

variable "github_owner" {
  description = "GitHub account that owns the repository"
  type        = string
  default     = "oscarmarkiewicz-aws"
}

variable "github_owner_id" {
  description = "Numeric ID of the GitHub owner (part of the immutable OIDC subject claim)"
  type        = number
  default     = 366102904
}

variable "github_repo" {
  description = "Repository name"
  type        = string
  default     = "aws-cicd-pipeline"
}

variable "github_repo_id" {
  description = "Numeric ID of the repository (part of the immutable OIDC subject claim)"
  type        = number
  default     = 1498218033
}

variable "create_oidc_provider" {
  description = "false = reuse the GitHub OIDC provider that already exists in the account"
  type        = bool
  default     = true
}
