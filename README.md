# Stock Cloud Infrastructure

## Start here: local deployment lab

The repository now includes a runnable local lab that does not require an AWS or Azure account.
It deploys the real Stock API behind Nginx with PostgreSQL, checks readiness, and restores
the last healthy application image when a release fails. The AWS Terraform implementation
below remains a separate deployment target; cloud deployment has not yet been verified.

```bash
# Prerequisites: Docker Engine + Compose with --wait support, Git, Bash,
# curl, jq, OpenSSL, tar and flock. Keep a stock-api checkout next to this repo.
bash scripts/lab.sh build
bash scripts/lab.sh deploy
bash scripts/lab.sh smoke
curl http://127.0.0.1:18080/products
```

Read [the local lab guide](local/README.md) for architecture, walkthrough, rollback,
test scenarios, cleanup and an accurate portfolio description.

---

## AWS deployment target

A single-instance AWS infrastructure lab for the [Stock API](https://github.com/Reyhanhad/stock-api). The application repository owns its build and image publication; this repository provisions infrastructure and deploys a selected published image. This is a portfolio lab, not a production or high-availability environment.

## Architecture

```mermaid
flowchart TD
    A[stock-api CI] --> B[GHCR image: commit SHA]
    C[stock-cloud-infra GitHub Actions] -->|OIDC| D[IAM deploy role]
    D --> E[SSM custom deployment document]
    T[Terraform] --> V
    subgraph V[AWS VPC / public subnet]
      subgraph H[EC2 Amazon Linux 2023]
        N[Nginx loopback:8080] --> P[Stock API container]
        P --> DB[PostgreSQL container]
        DB --> VOL[Docker volume on encrypted EBS]
      end
    end
    E --> H
    B --> P
    U[Developer with SSM permissions] -->|Session Manager tunnel| N
```

- A public IPv4 address provides outbound connectivity, but the security group allows **no inbound traffic**. Neither SSH nor the database is exposed. This is a public subnet with restricted ingress, not a private subnet.
- IAM instance role enables SSM. IMDSv2 is required and the root EBS volume is encrypted.
- The bootstrap installs Docker, Nginx and the deployment script. DB credentials are generated on the host and never passed to Terraform or GitHub. The DB uses an internal Docker network and persistent named volume.
- The deploy script pulls a SHA-tagged image, checks `/ready` through Nginx, and attempts to restore the previous local API image if the new one fails. There is brief downtime and no database migration rollback. Full SHA tags are version labels, not cryptographic digest pinning.
- Optional GitHub OIDC uses a role limited to the custom deployment document and the specific EC2 instance; no permanent AWS credentials are stored in GitHub. GitHub deploys only via manual workflow dispatch from `main`.

## 0. Before starting

Install AWS CLI v2, Terraform >=1.9, Git, Bash, and the AWS Session Manager plugin on your computer. Use AWS IAM Identity Center (`aws configure sso`) or another short-lived authenticated CLI profile with the permissions to provision EC2, VPC, IAM, SSM and related resources. Never use the root account. If you use a named profile, `export AWS_PROFILE=your-profile`.

**AWS can charge for EC2, EBS, public IPv4, and network usage even on a student account.** Check your credits/plan, set a budget alert (not a spending cap), and review the plan before applying. This lab avoids NAT Gateway, load balancer, and RDS to limit cost. Use a short-lived test deployment and destroy afterward. Do not use real inventory or credentials. Default region: Singapore; instance: t3.micro with 16 GiB gp3 root disk. CPU/memory/disk use may require sizing up, at additional cost.

```bash
aws sts get-caller-identity
terraform version
```

## 1. Validate and provision

From the repository root:

```bash
cp infra/terraform.tfvars.example infra/terraform.tfvars
terraform -chdir=infra fmt
terraform -chdir=infra init
terraform -chdir=infra validate
terraform -chdir=infra plan -out=lab.tfplan
# Check costs, permissions and expected resources before continuing.
terraform -chdir=infra apply lab.tfplan
```

Keep local state and plan files private; do not commit them. Commit `.terraform.lock.hcl` after init. Local state is intentional for a one-person lab; remote state is a future improvement. Do not delete state before cleanup. The AMI is looked up from a public SSM parameter, so future plans can propose replacing the instance if the AMI changes. Changing the bootstrap script does not automatically rerun cloud-init on an existing host; explicitly plan replacement only after backing up data, or update the host through a separately reviewed SSM procedure.

```bash
export INSTANCE_ID=$(terraform -chdir=infra output -raw instance_id)
export AWS_REGION=$(terraform -chdir=infra output -raw aws_region)
export DEPLOY_DOCUMENT=$(terraform -chdir=infra output -raw deploy_document)
aws ssm describe-instance-information --region "$AWS_REGION" \
  --filters "Key=InstanceIds,Values=$INSTANCE_ID"
```

Wait until the node is Online and bootstrap completes. Check with a Session Manager shell (`aws ssm start-session --region "$AWS_REGION" --target "$INSTANCE_ID"`):

```bash
sudo cloud-init status --long
sudo test -f /opt/stock-cloud/bootstrap-complete && echo ready
sudo systemctl status docker nginx amazon-ssm-agent --no-pager
```

## 2. Deploy an existing Stock API image

Choose a 40-character lowercase commit SHA whose image is successfully published to `ghcr.io/reyhanhad/stock-api` by its CI workflow. The GHCR package must be public for this lab; the repository being public does not prove package visibility. Check the package and image tag before proceeding. A private package would require an additional registry authentication design.

```bash
export IMAGE_TAG=REPLACE_WITH_PUBLISHED_40_CHARACTER_SHA
bash scripts/deploy-ssm.sh "$INSTANCE_ID" "$AWS_REGION" "$DEPLOY_DOCUMENT" "$IMAGE_TAG"
```

Do not include angle brackets or a fake SHA. The script rejects invalid tags and reports SSM execution results. Initial setup fetches the SQL initialization folder from the same source commit. Subsequent deploys preserve database data; changing the schema requires a separate migration strategy.

## 3. Smoke test via Session Manager

Keep this command running in one terminal:

```bash
aws ssm start-session --region "$AWS_REGION" --target "$INSTANCE_ID" \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["8080"],"localPortNumber":["8080"]}'
```

In a second terminal:

```bash
curl -fsS http://localhost:8080/health
curl -fsS http://localhost:8080/ready
curl -fsS http://localhost:8080/products
curl -fsS -X POST http://localhost:8080/products \
  -H 'Content-Type: application/json' -d '{"name":"Lab demo","stock":5}'
curl -fsS http://localhost:8080/products
```

The lab is intentionally not publicly accessible because the current API has no verified public-facing authentication or TLS. SSM access is authenticated; keep the tunnel local.

## 4. Enable GitHub Actions deployment (optional)

Create a repository named `stock-cloud-infra` under `Reyhanhad`, or update `github_repository` to your actual owner/repo. In IAM, create or reuse the GitHub OIDC provider URL `https://token.actions.githubusercontent.com` with audience `sts.amazonaws.com`. Put its ARN in `infra/terraform.tfvars` as `github_oidc_provider_arn`, then run Terraform plan and apply again. No OIDC provider is created by this project, because it is usually account-wide and may already exist.

In GitHub repository **Settings → Secrets and variables → Actions → Variables**, create the following repository variables (not AWS access-key secrets):

| Variable | Value |
|---|---|
| `AWS_ROLE_ARN` | `terraform -chdir=infra output -raw github_role_arn` |
| `AWS_REGION` | `terraform -chdir=infra output -raw aws_region` |
| `INSTANCE_ID` | `terraform -chdir=infra output -raw instance_id` |
| `DEPLOY_DOCUMENT` | `terraform -chdir=infra output -raw deploy_document` |

Protect `main` and restrict who can edit workflows. The trust policy matches the exact repository and `main` branch; do not add a GitHub environment to the deploy job without updating the OIDC subject condition. The role permits selecting any matching SHA from the fixed GHCR repository via a custom SSM document, so repository maintainers and the image publisher are trusted. Use the Actions tab → **Deploy Stock API to AWS** → **Run workflow**, and enter the published SHA. Terraform apply is deliberately manual; CI performs Terraform init/validate without AWS credentials.

## 5. Demonstrate reliability and rollback

1. Save the output of `/ready` and `/products` after deployment A.
2. Publish a second compatible image B through the application repository CI; deploy B. Verify A's test inventory remains.
3. Deploy a nonexistent SHA to show that a pull failure leaves the existing application running.
4. For the health-check rollback scenario, publish a deliberately failing **lab-only** image using a separate temporary commit/workflow; verify deployment exits unsuccessfully and the old local image is restored. Do not intentionally break a shared application or production branch. If not testing this, describe rollback as implemented but unverified.
5. Capture the GitHub Actions logs, AWS VPC/EC2/SSM configuration, and smoke test output (redact account IDs/credentials). Keep a short engineering write-up of what worked and what failed.

Troubleshooting through an authorized SSM shell:

```bash
sudo cloud-init status --long
sudo journalctl -u nginx -n 50 --no-pager
sudo docker ps -a
sudo docker logs --tail 50 stock-api
sudo docker logs --tail 50 stock-db
sudo cat /opt/stock-cloud/current-sha
```

Do not print `db.env` or full Docker inspect output containing environment secrets. The scripts do not prune images automatically; check disk usage before extended testing. Local volumes survive container replacements but not instance/root-volume destruction. Back up non-demo data before any infrastructure replacement.

## 6. Cleanup (important)

Stop the SSM tunnel. From the same directory and AWS account/profile used to create infrastructure:

```bash
terraform -chdir=infra plan -destroy
terraform -chdir=infra destroy
```

Confirm that EC2, EBS and related lab resources are removed in AWS and check billing. The database volume is lost when the instance root disk is deleted. The separately created OIDC provider is not managed/destroyed by this project. Remove obsolete GitHub deployment variables.

## Portfolio milestones

- [ ] Terraform init, validate, plan, apply succeeded in a lab account.
- [ ] EC2 appears as Online in SSM; no inbound security group rule.
- [ ] Stock API deployed from a real GHCR SHA and passed health/readiness checks.
- [ ] PostgreSQL data survived an application redeploy.
- [ ] GitHub Actions deployment through OIDC succeeded.
- [ ] Failure and rollback scenarios tested and documented.
- [ ] Terraform destroy completed; billing checked.

Future improvements: remote Terraform state with locking; RDS in private subnets; CloudWatch metrics/alarms; HTTPS and authenticated API ingress; ECS or Kubernetes; automated security scanning. Add only verified work to your CV.

## References

- https://github.com/Reyhanhad/stock-api
- https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/instance
- https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-sessions-start.html
- https://docs.aws.amazon.com/systems-manager/latest/userguide/run-command-setting-up.html
- https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws
