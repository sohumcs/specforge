# Target B — AWS, on demand

The resume's exact stack (EC2, Elastic IP, security groups, S3, IAM, CloudWatch,
Terraform, Ansible, k3s) running the **same images and manifests** as the
always-on Oracle deploy. Bring it up for an interview, **tear it down the same
day**. Design: ADR-009, ADR-046. Costs: COSTS.md "Target B".

```
make aws-up      # terraform apply -> Ansible (harden, k3s, CloudWatch agent) -> deploy -> smoke test
make aws-down    # terraform destroy (releases the Elastic IP; empties and deletes the bucket)
```

## Before the first run (once)

All commands run in **WSL Ubuntu** (`make`, Terraform and Ansible; see RUNBOOK §1.2).

1. **Find out which kind of AWS account you have.**
   - *Normal / Free-plan account*: create an IAM user for yourself with
     `AdministratorAccess` (console → IAM → Users), then an access key
     ("Command Line Interface" use case). Run `aws configure` in WSL and paste it
     there, **not in chat**. Region: `us-east-1`.
   - *AWS Academy Learner Lab* (**this project's account**): open the lab →
     *Start Lab* → *AWS Details* → *AWS CLI: Show* → copy the block into
     `~/.aws/credentials` in WSL. These credentials expire when the lab session
     ends (about 4 hours), and the lab stops running instances then too, so
     start a fresh session right before the demo. `learner_lab = true` (already
     in the example tfvars) uses the lab's `LabInstanceProfile`, skips the AWS
     Budget (the lab caps spend from your lab credits itself) and allows sizes
     up to `large`. If the lab refuses `m7i-flex.large`, set
     `instance_type = "t3.large"`.
2. **Terraform in WSL:** `sudo apt-get install -y terraform` from HashiCorp's apt
   repo (https://developer.hashicorp.com/terraform/install#linux).
3. **A second DuckDNS subdomain**, `specforge-sohum-aws`, on the same DuckDNS
   account (same token). Target A keeps its own name.
4. `cp infra/terraform/aws/terraform.tfvars.example infra/terraform/aws/terraform.tfvars`
   and set `alert_email` and `ssh_ingress_cidrs` (your IP:
   `curl -s https://checkip.amazonaws.com`).

## Demo day

```bash
export DUCKDNS_TOKEN=... ACME_EMAIL=you@example.com
export GEMINI_API_KEY=... GROQ_API_KEY=...      # optional
make aws-up                                      # ~15 minutes
```
- Confirm the **SNS subscription e-mail** AWS sends, or the alarms can't e-mail you.
- The URL and the CloudWatch dashboard link are printed at the end.
- **CloudWatch tour for the interview:** dashboard *specforge* (CPU, memory and
  disk from the agent, network, alarm states, recent API errors from the
  container logs), Log groups `/specforge/containers` and `/specforge/system`,
  Alarms (status check with auto-recover, CPU, memory), Budgets → *specforge-monthly*.
- Screenshot the dashboard into `docs/img/aws-cloudwatch.png` the first time.

```bash
make aws-down      # same day. Then check: EC2 → Elastic IPs is empty.
```

## What it costs

Paid from AWS credits on new accounts (COSTS.md). For a 4-hour demo on the
default `m7i-flex.large`: about $0.40 of instance time + $0.02 for the Elastic
IP, plus pennies of S3 and EBS. CloudWatch and Budgets stay within their free
allowances. Left running, the instance and Elastic IP would cost ~$75/month,
so **`make aws-down` is part of the demo**, and the $1 budget e-mails you if
anything is left behind.

## If Terraform state is lost

State is local (`infra/terraform/aws/terraform.tfstate` in WSL). If it's gone,
find leftovers by tag: console → *Resource Groups & Tag Editor* →
`Project = specforge` in the region, and delete the instance, Elastic IP,
bucket, VPC, log groups, alarms, dashboard, SNS topic and budget.
