# Network from terraform-aws-platform (envs/dev/network)
data "terraform_remote_state" "network" {
  backend = "s3"

  config = {
    bucket = var.state_bucket
    key    = "envs/dev/network/terraform.tfstate"
    region = var.region
  }
}

data "aws_vpc" "this" {
  id = data.terraform_remote_state.network.outputs.vpc_id
}

# Created once by infra/oidc, so the deploy role never needs to create IAM roles
data "aws_iam_role" "execution" {
  name = "aws-cicd-ecs-execution"
}

locals {
  name               = "aws-cicd-pipeline"
  service_name       = "aws-cicd-pipeline-api"
  container_name     = "api"
  vpc_id             = data.terraform_remote_state.network.outputs.vpc_id
  vpc_cidr           = data.aws_vpc.this.cidr_block
  public_subnet_ids  = data.terraform_remote_state.network.outputs.public_subnet_ids
  private_subnet_ids = data.terraform_remote_state.network.outputs.private_subnet_ids
}
