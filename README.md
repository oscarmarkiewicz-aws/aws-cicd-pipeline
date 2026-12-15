# AWS CI/CD Pipeline

[![CI](https://github.com/oscarmarkiewicz-aws/aws-cicd-pipeline/actions/workflows/ci.yml/badge.svg)](https://github.com/oscarmarkiewicz-aws/aws-cicd-pipeline/actions/workflows/ci.yml)
[![Deploy](https://github.com/oscarmarkiewicz-aws/aws-cicd-pipeline/actions/workflows/deploy.yml/badge.svg)](https://github.com/oscarmarkiewicz-aws/aws-cicd-pipeline/actions/workflows/deploy.yml)

CI/CD pipeline in **GitHub Actions** that deploys a containerised **Node.js** API to **Amazon ECS on AWS Fargate** behind an **Application Load Balancer**.
GitHub authenticates to AWS with **OpenID Connect (OIDC)** and short-lived **IAM** role sessions, so there are no AWS access keys anywhere. Infrastructure is **Terraform**, images are stored in **Amazon ECR**, and the service runs in the private subnets of the dev network from [terraform-aws-platform](https://github.com/oscarmarkiewicz-aws/terraform-aws-platform).

> **No long-lived credentials:** GitHub never stores an AWS key. Each job gets a one-hour session for a role that trusts only this repository.

---

## What it does

| #   | Step                                                  | Why it matters                                                         |
| --- | ----------------------------------------------------- | ---------------------------------------------------------------------- |
| 1   | Pull request: app tests, `terraform fmt` / `validate` | Broken code or unformatted Terraform never reaches `main`              |
| 2   | Pull request: Trivy IaC scan (HIGH and CRITICAL)      | Insecure Terraform or Dockerfile settings fail the check               |
| 3   | Pull request: `terraform plan` posted as a comment    | The reviewer sees the infrastructure change before merging             |
| 4   | Merge to `main`: `terraform apply`                    | The infrastructure is always the reviewed code, applied from one place |
| 5   | Image build on the runner, push to ECR, tag = git SHA | Every running container maps to one commit, tags are never reused      |
| 6   | ECS deploy and wait for a stable service              | The job fails if the new tasks do not become healthy                   |
| 7   | Smoke test against the ALB                            | Proves the new version answers on the public endpoint                  |
| 8   | Manual destroy workflow with a typed confirmation     | Paid resources run only for the demo                                   |

---

## Architecture

```text
Pull request → CI (tests, fmt/validate, Trivy, plan → PR comment) → merge → Deploy (OIDC → terraform apply → build → ECR → ECS Fargate → smoke test) → ALB → API
```

---

## How it works

1. A pull request to `main` starts `ci.yml`: app tests, Terraform checks and the Trivy scan run in parallel.
2. When they pass, the plan job assumes `aws-cicd-plan` through OIDC, runs `terraform plan` for `infra/app` and creates or updates one comment on the pull request.
3. A merge to `main` that changes `app/`, `infra/app/` or `deploy.yml` starts `deploy.yml`, which assumes `aws-cicd-deploy`.
4. Terraform applies `infra/app`: ECR repository, ECS cluster, base task definition, Fargate service, ALB, target group, security groups and log group. Network IDs are read from the platform state with `terraform_remote_state`.
5. The image is built for `linux/amd64` on the runner and pushed to ECR with the commit SHA as the tag.
6. The latest task definition revision is rendered with the new image and `APP_VERSION`, registered and deployed. The job waits until the service is stable; the deployment circuit breaker rolls back a failed deployment.
7. The smoke test calls `/health` and `/` on the ALB and checks that the returned version equals the commit SHA.
8. `destroy.yml` is started by hand, checks the confirmation input and destroys `infra/app`, including the task definition revisions registered by the pipeline.

---

## Repository structure

```text
aws-cicd-pipeline/
├── .github/
│   ├── workflows/
│   │   ├── ci.yml          # Pull request: tests, fmt/validate, Trivy, plan + PR comment
│   │   ├── deploy.yml      # Push to main: apply, build, push, deploy, smoke test
│   │   └── destroy.yml     # Manual: terraform destroy of infra/app
│   └── dependabot.yml      # GitHub Actions and npm updates
├── app/                    # Node.js API, node:test unit tests, Dockerfile
├── infra/
│   ├── oidc/               # Applied locally once: OIDC provider, CI roles, task execution role
│   └── app/                # Applied by the pipeline: ECR, ECS, ALB, security groups, logs
├── docs/
│   └── screenshots/
├── .gitignore
└── README.md
```

---

## Configuration

**GitHub Actions** (set with `gh`, values are not in the repository)

| Name                  | Type     | Description                                      |
| --------------------- | -------- | ------------------------------------------------ |
| `AWS_PLAN_ROLE_ARN`   | Secret   | Role for `terraform plan` on pull requests       |
| `AWS_DEPLOY_ROLE_ARN` | Secret   | Role for apply, image push, deploy and destroy   |
| `TF_STATE_BUCKET`     | Secret   | Shared S3 state bucket from terraform-aws-platform |
| `AWS_REGION`          | Variable | `eu-west-3`                                      |

**Terraform**

| Variable               | Root          | Default              | Description                                             |
| ---------------------- | ------------- | -------------------- | ------------------------------------------------------- |
| `state_bucket`         | `oidc`, `app` | —                    | State bucket, passed with `-var` / `TF_VAR_state_bucket` |
| `region`               | `oidc`, `app` | `eu-west-3`          | AWS region                                              |
| `github_owner`         | `oidc`        | `oscarmarkiewicz-aws` | Repository owner                                       |
| `github_owner_id`      | `oidc`        | `366102904`          | Owner ID, part of the OIDC subject claim                |
| `github_repo`          | `oidc`        | `aws-cicd-pipeline`  | Repository name                                         |
| `github_repo_id`       | `oidc`        | `1498218033`         | Repository ID, part of the OIDC subject claim           |
| `create_oidc_provider` | `oidc`        | `true`               | `false` = reuse an existing GitHub OIDC provider        |
| `container_port`       | `app`         | `3000`               | Port the API listens on                                 |
| `cpu` / `memory`       | `app`         | `256` / `512`        | Fargate task size                                       |
| `log_retention_days`   | `app`         | `7`                  | Container log retention                                 |

---

## Deployment

#### Part 1 — GitHub OIDC provider and IAM roles

**What I did:** Applied `infra/oidc` locally with a saved plan. It creates the GitHub OIDC provider, a read-only role for pull requests, a deploy role for `main` and the ECS task execution role. The trust policies use the immutable subject format that GitHub uses for repositories created after July 2026 (`repo:<owner>@<owner-id>/<repo>@<repo-id>:...`), so a renamed or recreated repository with the same name cannot assume the roles.

| Setting | Value |
|---|---|
| Path | `infra/oidc` (applied locally, kept after cleanup) |
| Backend | S3, key `aws-cicd-pipeline/oidc/terraform.tfstate`, `use_lockfile = true`, bucket name passed at `init` |
| OIDC provider | `token.actions.githubusercontent.com`, audience `sts.amazonaws.com` |
| `aws-cicd-plan` trust | `sub` = `repo:oscarmarkiewicz-aws@366102904/aws-cicd-pipeline@1498218033:pull_request` |
| `aws-cicd-deploy` trust | `sub` = `...:ref:refs/heads/main` (push and `workflow_dispatch` on `main`) |
| `aws-cicd-ecs-execution` | Pull from one ECR repository, write to one log group |
| Session length | 1 hour |
| Tags | `Project = aws-cicd-pipeline`, `ManagedBy = terraform` |
| Resources | 7 |

![OIDC apply](docs/screenshots/aws-cicd-p1-oidc-apply.png)

![Role trust](docs/screenshots/aws-cicd-p1-oidc-role-trust.png)

#### Part 2 — Pull request checks and plan comment

**What I did:** Changed the message returned by `GET /` and its test on a feature branch and opened PR #1. All four checks passed and the plan job posted the `infra/app` plan as a comment. The plan showed no infrastructure changes, which is correct for an app-only change: the image is replaced by the deploy job, not by Terraform.

| Setting | Value |
|---|---|
| Workflow | `ci.yml`, on `pull_request` to `main` (checks also on push to `main`, without plan) |
| Jobs | App tests, Terraform fmt and validate, IaC scan (Trivy), Terraform plan |
| IaC scan | `aquasecurity/trivy-action` v0.36.0, pinned to the commit SHA, `HIGH,CRITICAL`, exit code 1 |
| Plan comment | One comment per PR, updated on each push (hidden marker), account ID replaced with `<account-id>` |
| Permissions | `contents: read`; plan job adds `id-token: write`, `pull-requests: write` |
| Pull request | [#1 Update welcome message](https://github.com/oscarmarkiewicz-aws/aws-cicd-pipeline/pull/1), squash merge |

![PR checks](docs/screenshots/aws-cicd-p2-pr-checks.png)

![Plan comment](docs/screenshots/aws-cicd-p2-plan-comment.png)

#### Part 3 — Deploy on merge

**What I did:** The squash merge of PR #1 started `deploy.yml`. Terraform found nothing to change, the runner built and pushed the image tagged with the merge commit SHA, and the ECS deploy registered a new task definition revision and rolled it out. The deployment finished in about two minutes and the smoke test confirmed the new version.

| Setting | Value |
|---|---|
| Workflow | `deploy.yml`, on push to `main` (paths `app/**`, `infra/app/**`, `deploy.yml`) |
| Jobs | App tests → Terraform apply → Build and push image → Deploy to ECS → Smoke test |
| Concurrency | Group `aws-cicd-pipeline-dev`, shared with `destroy.yml`, no cancel |
| Image | ECR `aws-cicd-pipeline`, tag = git SHA, immutable tags, scan on push, last 10 images kept |
| Task definition | Latest revision rendered with `amazon-ecs-render-task-definition`, image and `APP_VERSION` replaced |
| Deploy | `amazon-ecs-deploy-task-definition`, desired count 1, waits for service stability |
| Service | Fargate, 0.25 vCPU / 512 MiB, private subnets, no public IP, circuit breaker with rollback |
| Terraform and the pipeline | The service ignores `task_definition` and `desired_count`, so `apply` never reverts a deployment |
| Run | [Deploy after the merge](https://github.com/oscarmarkiewicz-aws/aws-cicd-pipeline/actions/runs/49624024279), 4 min 26 s |

![Deploy run](docs/screenshots/aws-cicd-p3-deploy-run.png)

![ECS deployment](docs/screenshots/aws-cicd-p3-ecs-deployment.png)

#### Part 4 — Version change after the merge

**What I did:** Called the ALB before and after the merge. The version changed from the commit of the first deploy to the merge commit of PR #1, together with the new message.

| Item | Before | After |
|---|---|---|
| `version` | `c1ad38e` | `a9f84be` |
| `message` | Hello from ECS Fargate, deployed by GitHub Actions | Hello from ECS Fargate, shipped on merge to main with GitHub Actions and OIDC |
| Task definition | `aws-cicd-pipeline-api:2` | `aws-cicd-pipeline-api:3` |

![Curl versions](docs/screenshots/aws-cicd-p4-curl-versions.png)

#### Part 5 — Cleanup

**What I did:** Ran `destroy.yml` with the confirmation input, then destroyed the platform dev network locally with `plan -destroy -out tfplan` and checked with the AWS CLI that nothing billable was left. `infra/oidc` stays: IAM roles and the OIDC provider cost nothing, and the pipeline can bring the environment back with the network and one run of `deploy.yml`.

- [x] `destroy.yml` (`workflow_dispatch`, input `destroy`): 15 resources in `infra/app`
- [x] Task definition revisions registered by the pipeline deregistered and deleted
- [x] Platform dev network destroyed: 20 resources, including both NAT Gateways and Elastic IPs
- [x] Checked with the AWS CLI: no ALB, target group, ECS service or cluster, ECR repository, log group or security group from this project, no NAT Gateway or Elastic IP
- [x] `infra/oidc` kept (OIDC provider, `aws-cicd-plan`, `aws-cicd-deploy`, `aws-cicd-ecs-execution`)
- [x] State bucket kept

![Destroy run](docs/screenshots/aws-cicd-p5-destroy-run.png)

![Cleanup output](docs/screenshots/aws-cicd-p5-cleanup-output.png)

---

## Cost estimate

Prices for eu-west-3 from the AWS Price List API. The network was up for about 35 minutes, the ALB for about 20 minutes and one Fargate task for about 17 minutes.

| Resource | Price | Demo run |
|---|---|---|
| NAT Gateway (2) | $0.05 per hour each | ~$0.10 (billed per started hour) |
| Public IPv4 (2 NAT + 2 ALB) | $0.005 per hour each | ~$0.01 |
| Application Load Balancer | $0.02646 per hour + $0.0084 per LCU-hour | ~$0.04 |
| Fargate, 0.25 vCPU / 0.5 GB | $0.0486 per vCPU-hour, $0.0053 per GB-hour | < $0.01 |
| ECR, CloudWatch Logs, S3 state | Per GB | < $0.01 |
| **Total** | | **~$0.16** |

Left running 24/7, the same environment would cost about $120 per month, mostly NAT Gateways ($73). GitHub Actions minutes are free for public repositories.

---

## Security

- **OIDC instead of keys:** jobs request a GitHub OIDC token and exchange it for a one-hour role session. No AWS access key exists in GitHub or in the repository.
- **Trust conditions:** both roles require `aud = sts.amazonaws.com` and an exact `sub`. The plan role accepts only pull request jobs of this repository, the deploy role only jobs on `main`. The subject contains the owner and repository IDs, not only the names.
- **Least privilege:** the plan role can only read (`Describe*`, `List*` on the services in `infra/app`), read the two state objects and write the `.tflock` object. The deploy role is limited to one ECR repository, one ECS cluster, service and task definition family, ALB resources named `aws-cicd-pipeline*`, security groups tagged `Project = aws-cicd-pipeline` in the platform VPC, one log group and its own state key.
- **No IAM writes from the pipeline:** the task execution role is created in `infra/oidc`; the deploy role can only `iam:PassRole` it to `ecs-tasks.amazonaws.com`.
- **Network:** tasks run in private subnets without public IPs and accept traffic only from the ALB security group. The ALB accepts HTTP 80 from the internet and sends traffic only to the task security group.
- **Workflows:** `contents: read` by default, `id-token: write` and `pull-requests: write` only on the jobs that need them. AWS account ID masked in logs and replaced in the plan comment.
- **Secrets only in GitHub:** role ARNs and the state bucket name are Actions secrets; no account IDs, ARNs or emails are in this repository.
- **Accepted scan findings:** three Trivy findings are ignored inline with a reason: the public ALB, HTTP without TLS (no domain) and HTTPS egress to `0.0.0.0/0` for ECR and CloudWatch Logs through the NAT Gateways.

---

## Next steps

- **HTTPS** with a custom domain, an ACM certificate and an HTTP-to-HTTPS redirect
- **CloudWatch alarms** on 5xx responses and unhealthy targets, used by the deployment as rollback triggers
- **Blue/green deployments** with CodeDeploy or the ECS native blue/green strategy
- **Prod environment** with a GitHub environment, required reviewers and a separate role
- **VPC endpoints** for ECR and CloudWatch Logs, so tasks do not need internet egress
- **Image scan** of the built image in the deploy job before it is pushed

---

## Summary

- **GitHub Actions CI/CD:** pull request checks with a Terraform plan comment, apply, build and ECS deploy on merge, and a manual destroy, with one concurrency group for all changes to the environment.
- **OIDC federation:** no stored AWS credentials; two roles with exact subject conditions based on repository IDs.
- **Least-privilege IAM:** a read-only plan role and a deploy role scoped by name, tag and service, without permission to create IAM roles.
- **Terraform and ECS together:** Terraform owns the infrastructure, the pipeline owns the image version, and neither overwrites the other.
- **Safe releases:** immutable SHA tags, service stability wait, circuit breaker with rollback and a smoke test that checks the deployed version.
- **Cost control:** the environment ran only for the demo and was destroyed afterwards, verified with the AWS CLI.
