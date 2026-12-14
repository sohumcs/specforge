# Runbook — Target A (Oracle Cloud Always Free, k3s)

Everything to stand up, operate and recover the always-on demo. Design reasons
are in DECISIONS.md (ADR-001, 008, 010, 038–044); costs in COSTS.md.

```
laptop ── terraform ──► OCI: compartment, VCN, A1 VM, backup bucket, IAM (state in OCI)
laptop ── ansible ────► VM: admin user, sshd/fail2ban/iptables, DuckDNS, k3s,
                         cert-manager, monitoring, secrets, deployer identity
GitHub ── CD ─────────► (SSH tunnel) k3s API as "deployer": migrate → rollout → smoke → rollback
```

Commands are written for **WSL Ubuntu** (Ansible has no Windows control node,
ADR-013). Terraform also works in Windows PowerShell.

---

## 1. One-time setup

### 1.1 Accounts (you, in a browser; never paste keys into chat)
| What | Where | You end up with |
|---|---|---|
| Oracle Cloud Free Tier | cloud.oracle.com | a tenancy; note your **home region** |
| OCI API signing key | Console → Profile → *API keys* → Add → *Generate* | `~/.oci/config` + `~/.oci/oci_api_key.pem` (paste the config preview it shows) |
| DuckDNS | duckdns.org (sign in with GitHub) | subdomain `specforge-sohum` + a **token** |
| UptimeRobot | uptimerobot.com | free account (step 1.7) |
| Gemini + Groq | aistudio.google.com, console.groq.com | fresh API keys |

### 1.2 Local tools and keys
```bash
sudo apt install -y python3-venv && python3 -m venv ~/.venvs/ansible
~/.venvs/ansible/bin/pip install "ansible-core==2.22.1" && source ~/.venvs/ansible/bin/activate
ansible-galaxy collection install -r infra/ansible/requirements.yml
ssh-keygen -t ed25519 -f ~/.ssh/id_ed25519            # your admin key (skip if you have one)
ssh-keygen -t ed25519 -f ~/.ssh/specforge_deploy -N "" -C specforge-cd   # CI's key
```

### 1.3 Terraform state bucket (once)
```bash
cd infra/terraform/oracle/bootstrap
terraform init
terraform apply -var tenancy_ocid=ocid1.tenancy... -var region=<home-region>
terraform output -raw backend_hcl > ../backend.hcl
```

### 1.4 The VM
```bash
cd infra/terraform/oracle
cp terraform.tfvars.example terraform.tfvars   # fill in tenancy + region
terraform init -backend-config=backend.hcl
terraform plan && terraform apply              # writes infra/ansible/inventory/oracle.ini
```
*Out of host capacity?* Free A1 capacity is per availability domain. Set
`availability_domain_index = 1` (or 2) and apply again, or retry later.

### 1.5 Configure the server
```bash
cd infra/ansible
ansible-playbook bootstrap.yml                 # once, as "ubuntu": creates "ops"
export DUCKDNS_TOKEN=... ACME_EMAIL=you@example.com
export GEMINI_API_KEY=... GROQ_API_KEY=...     # optional; demo works without
ansible-playbook site.yml                      # idempotent, safe to re-run
```
At the end it prints the `gh` commands for step 1.6.

### 1.6 Connect CD
```bash
gh secret set DEPLOY_KUBECONFIG  < infra/ansible/out/kubeconfig-deployer
gh secret set DEPLOY_KNOWN_HOSTS < infra/ansible/out/known_hosts
gh secret set DEPLOY_SSH_KEY     < ~/.ssh/specforge_deploy
gh variable set DEPLOY_HOST --body specforge-sohum.duckdns.org
gh workflow run CD          # or merge any PR to main
```
GHCR packages created by the first run are private by default. Make
`specforge-backend` and `specforge-web` **public** (package → *Package
settings* → *Change visibility*) so k3s can pull them without credentials.

### 1.7 External monitoring
UptimeRobot → *New monitor* → HTTP(s) → `https://<host>/ready`, 5-minute
interval, alert contact = your e-mail. Add a second keyword monitor on `/`
for the text `SPECForge`. Put the public status-page badge in the README.

---

## 2. Everyday operations

| Task | Command |
|---|---|
| SSH in | `ssh ops@specforge-sohum.duckdns.org` |
| Pods / events | `sudo kubectl -n specforge get pods`, `sudo kubectl -n specforge get events --sort-by=.lastTimestamp` |
| Logs | `sudo kubectl -n specforge logs deploy/api -f` (also `worker`, `beat`, `web`) |
| Certificate | `sudo kubectl -n specforge describe certificate specforge-tls` |
| Run a backup now | `sudo kubectl -n specforge create job --from=cronjob/pg-backup backup-manual-$(date +%s)` |
| Reset the demo sandbox | `sudo kubectl -n specforge exec deploy/api -- python -m app.seed` |
| Re-apply server config | `ansible-playbook site.yml` (or `--tags platform`) |

### Open Grafana / Prometheus (not public)
```bash
ssh -L 3000:127.0.0.1:3000 -L 9090:127.0.0.1:9090 ops@specforge-sohum.duckdns.org \
  'sudo kubectl -n monitoring port-forward svc/grafana 3000:3000 & sudo kubectl -n monitoring port-forward svc/prometheus 9090:9090'
# http://localhost:3000 (user admin) · http://localhost:9090/alerts
# password: sudo kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.password}' | base64 -d
```

### Restore the database
```bash
sudo /opt/specforge/restore.sh            # list backups
sudo /opt/specforge/restore.sh latest     # asks you to type "restore"
```
It stops the API, worker and beat, restores with `pg_restore --clean`, starts
them again and prints `/ready`. **Restore drill:** run it against the newest
backup after first deploy and once per quarter; note the date in PROGRESS.md.

### Demonstrate the automatic rollback
Actions → **CD** → *Run workflow* → tick **force_smoke_failure**. The new
release rolls out, the smoke test fails on purpose, the previous SHA is
re-applied and smoke-tested, and the run ends red with a "Rolled back" summary.

### Rotate secrets
- **LLM keys:** export the new ones and `ansible-playbook site.yml --tags platform`,
  then `kubectl -n specforge rollout restart deploy/api deploy/worker` (as ops).
- **JWT secret** (logs everyone out): `sudo kubectl -n specforge delete secret specforge-app`,
  re-run `--tags platform` (re-created with the same DB password), restart api/worker/beat.
- **DB password:** `ALTER USER specforge PASSWORD ...` inside postgres, then update both
  `specforge-db` and `specforge-app`; deliberately manual.
- **CD SSH key:** new key pair → update `deploy_ssh_pubkey_file`, re-run `--tags harden`,
  `gh secret set DEPLOY_SSH_KEY`.
- **Deployer token:** `sudo kubectl -n specforge delete secret deployer-token`, re-run
  `--tags platform`, `gh secret set DEPLOY_KUBECONFIG < infra/ansible/out/kubeconfig-deployer`.

### Upgrade k3s or cert-manager
Bump `k3s_version` / `cert_manager_version` in `infra/ansible/group_vars/specforge.yml`
(read the release notes first), open a PR, then `ansible-playbook site.yml --tags k3s,platform`.

### Terraform plan in CI (optional)
The Infra workflow plans on PRs once these secrets exist: `OCI_CLI_CONFIG`
(your `~/.oci/config` contents), `OCI_CLI_KEY` (the API private key),
`TF_BACKEND_HCL` and `TF_VARS`. Best practice is a separate, read-only OCI
user for this rather than your admin key.

---

## 3. When things go wrong

| Symptom | Likely cause → fix |
|---|---|
| Site down, SSH works | `sudo kubectl -n specforge get pods`; check `describe pod` for OOMKilled / ImagePullBackOff (GHCR package still private?) |
| Certificate stays `False` | port 80 blocked (security list / iptables) or DuckDNS not pointing here: `dig +short <host>`, `systemctl status duckdns` |
| Visitors all hit the rate limit together | Traefik lost `externalTrafficPolicy: Local` → `--tags platform` |
| CD can't connect | host key changed (rebuilt VM) → re-run Ansible, update `DEPLOY_KNOWN_HOSTS`; or fail2ban banned a runner: `sudo fail2ban-client status sshd` |
| VM unreachable after a long idle week | Oracle reclaims idle Always Free instances (ADR-001); Prometheus scraping + UptimeRobot keep it busy. Rebuild = `terraform apply` + Ansible + restore latest backup |
| Generations all say "demo" | provider keys missing/expired or quota hit: `/status` page shows each provider and its circuit breaker |
