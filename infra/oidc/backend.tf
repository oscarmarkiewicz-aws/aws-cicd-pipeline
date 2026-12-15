# Partial backend config: the bucket name is passed at init time, so it is not stored in the repo.
# terraform init -backend-config="bucket=<state-bucket-name>"
terraform {
  backend "s3" {
    key          = "aws-cicd-pipeline/oidc/terraform.tfstate"
    region       = "eu-west-3"
    encrypt      = true
    use_lockfile = true
  }
}
