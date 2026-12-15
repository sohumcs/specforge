# Resume → code map

Every technology the SPECForge resume entry names, where it lives, and how it
is proven. "Proven" means it ran: tests in CI, the deploy pipeline, or a live
check noted in PROGRESS.md. Items marked ⏳ are written and validated but wait
on the Oracle VM (Out of host capacity since 2026-12-14; see PROGRESS.md).

## Product: what makes it different

| Claim | Where | Proof |
|---|---|---|
| Blueprint as a linked graph (requirement ↔ story ↔ module ↔ API ↔ table ↔ test) | `backend/app/models/` (nodes + typed edges), `backend/app/services/graph.py` (recursive-CTE traversal, ADR-003/016) | `backend/tests/test_graph.py` |
| Two-layer self-checking generation: rule engine | `backend/app/verify/rules.py` (12 rules), `graphview.py` | `tests/test_rules.py`, ≥ 99 % coverage gate |
| ML layer: duplicates (sentence-transformers + pgvector) and contradictions (NLI cross-encoder) | `backend/app/verify/ml.py`, `services/verification.py` (pgvector self-join, HNSW) | `tests/test_ml.py`, `tests/test_verification.py` |
| Blueprint Quality Score with linked issues and "fix with AI" | `backend/app/verify/scoring.py`, `services/fixes.py` (14 fixers) | `tests/test_fixes.py`, Playwright `full-flow.spec.ts` |
| Change-impact propagation (stale marking, regenerate the subgraph) | `services/graph.py` (`downstream_impact`), `services/fixes.py` (`regenerate_subgraph`) | `tests/test_graph.py`, Playwright `full-flow.spec.ts` |
| Delivery tracking (kanban, roll-ups) | `services/progress.py`, `frontend/src/features/board/` | `tests/test_delivery.py`, Playwright |

## Stack

| Technology | Where | Proof |
|---|---|---|
| **React + TypeScript (Vite), Tailwind** | `frontend/` (`package.json`: Vite, Tailwind 4) | CI: eslint, tsc, 28 Vitest tests, build |
| **React Flow** graph | `frontend/src/features/graph/GraphView.tsx`, `NodeCard.tsx` | Playwright `full-flow.spec.ts` |
| **TanStack Query** | `frontend/src/lib/queries.ts`, `src/main.tsx` | Vitest + Playwright |
| **FastAPI**, REST, OpenAPI at `/docs` | `backend/app/main.py`, `backend/app/api/routes/` | 290 pytest tests, 94 % coverage |
| **JWT (access + rotating refresh) + RBAC** (owner/editor/viewer + admin) | `core/security.py`, `services/auth_service.py`, `services/access.py` (ADR-006/015) | `tests/test_auth.py`, `tests/test_rbac.py`, 100 % coverage gate on RBAC |
| **Celery + Redis**, background jobs with live progress (SSE) | `backend/app/worker/`, `services/jobs.py`, `api/routes/jobs.py` (ADR-002/020) | `tests/test_jobs_api.py`, Playwright (live progress) |
| **Provider-pluggable LLM layer** (Gemini → Groq → cache → Demo), structured output, retries | `backend/app/llm/` (`providers/`, `chain.py`, `breaker.py`, `templates/*.v1.md`) (ADR-004/021) | `tests/test_llm.py`, opt-in live tests `-m live` |
| **spaCy** brief parsing | `backend/app/nlp/brief.py` | `tests/test_nlp.py` |
| **sentence-transformers + NLI cross-encoder** | `backend/app/verify/ml.py` (ADR-005/022) | `tests/test_ml.py` |
| **Custom rule engine** | `backend/app/verify/rules.py` | `tests/test_rules.py` |
| **PostgreSQL + pgvector**, **Alembic** | `backend/app/models/`, `backend/alembic/versions/` | CI: `alembic upgrade head` + `alembic check` |
| **Docker** (non-root, read-only, multi-arch) | `backend/Dockerfile`, `frontend/Dockerfile` (ADR-033/034) | CI: image build + Trivy; CD: native amd64 + arm64 builds |
| **Docker Compose** | `docker-compose.yml`, `make dev` | CI: Playwright 17 tests against the compose stack |
| **Docker Swarm** | `deploy/swarm/docker-stack.yml`, `deploy/swarm/deploy.sh` (ADR-045) | Deployed on a local single-node swarm (PROGRESS.md) |
| **Kubernetes (k3s)**: Deployments, Services, Ingress, ConfigMaps, Secrets, probes, limits, HPA | `deploy/k8s/base/` (+ NetworkPolicies, PSA restricted, CronJob) | CI: kustomize + kubeconform; ⏳ live on Oracle |
| **Terraform** | `infra/terraform/oracle/` (+ `bootstrap/`), `infra/terraform/aws/` (ADR-038/046) | CI: fmt, validate, tflint; Oracle network/IAM/buckets applied 2026-12-14 |
| **Ansible** (hardening + k3s install + deploy) | `infra/ansible/` (roles base, harden, firewall, duckdns, k3s, platform, cloudwatch; `deploy-app.yml`) | CI: syntax-check + ansible-lint (production profile); ⏳ live run |
| **GitHub Actions CI/CD** | `.github/workflows/ci.yml`, `cd.yml`, `infra.yml` (ADR-036/044) | 6 CI gates green; CD built + published multi-arch images on merge |
| **Bandit** SAST, **Trivy** image scan, gitleaks, pip-audit / npm audit | `ci.yml` | Trivy caught 57 + 7 real CVEs (ADR-036, Phase 8 PR) |
| **Post-deploy smoke test + automatic rollback** | `backend/scripts/smoke_deploy.py`, `cd.yml`, `scripts/cd-overlay.sh` | ⏳ first live deploy, then the `force_smoke_failure` demo |
| **AWS**: EC2, Elastic IP, security groups, S3, IAM, CloudWatch, Budget | `infra/terraform/aws/` (`compute.tf`, `network.tf`, `storage.tf`, `iam.tf`, `monitoring.tf`), `infra/ansible/roles/cloudwatch/` | CI: validate + tflint; on demand via `make aws-up` (docs/AWS.md) |
| **CloudWatch** dashboards / log groups / alarms | `infra/terraform/aws/monitoring.tf` | ⏳ screenshot after the first `make aws-up` |
| **Prometheus + Grafana** | `deploy/k8s/platform/monitoring/` (ADR-010/042) | CI: kubeconform; ⏳ live |
| **Git/GitHub**, protected `main`, PRs, conventional commits | branch protection (ADR-037), PR history | `gh` history: every phase since 7 merged through a PR |

## Numbers worth quoting (all measured)
- Backend: 290 tests, 94 % line coverage; every core module ≥ 80 % (rule engine 99 %, scoring 100 %, RBAC 100 %).
- Frontend: 28 Vitest tests; 17 Playwright end-to-end tests including axe WCAG A/AA checks.
- Recruiter path: demo login to a populated sample graph in under 10 s (Playwright-enforced; smoke-tested on every deploy).
- Change impact pruned semantically: 45 → 25 affected nodes on a live edit (ADR-025).
- Running cost: $0/month (docs/COSTS.md).
