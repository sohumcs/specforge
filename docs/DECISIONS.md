# Architecture Decision Records

Short ADRs: context → decision → rejected alternatives. Status `Proposed` until Phase 1 is approved.

---

## ADR-001 — Target A host: Oracle Cloud Always Free Ampere A1 VM
**Status:** Proposed · 2026-11-26

**Context.** We need a free, always-on host for Postgres + Redis + Celery + two CPU ML models + k3s. Oracle **cut** the Always Free A1 allowance in 2026: the official page now says 1,500 OCPU-h + 9,000 GB-h/month, i.e. **2 OCPUs and 12 GB RAM** (it used to be 4 OCPU / 24 GB). 200 GB block storage, 20 GB object storage and 10 TB/month egress are also included.

**Decision.** One `VM.Standard.A1.Flex` instance at 2 OCPU / 12 GB, Ubuntu 24.04 arm64, single-node k3s. The memory budget in ARCHITECTURE §5 fits in about 7.5 GB of limits.

**Risks and how we handle them.**
- *Idle reclamation*: Oracle reclaims instances where CPU, network and memory are all under 20 % (p95) for 7 days. Our resident memory stays above 20 %, and we add uptime checks.
- *"Out of host capacity"* when creating A1 in popular regions: Terraform retries, and the RUNBOOK documents picking another availability domain.
- *The allowance shrinking again*: the split-PaaS fallback below stays documented.
- ARM only, so CI builds multi-arch images (amd64 + arm64).

**Rejected.**
- *Split PaaS* (free frontend host + free container host + managed Postgres/Redis): free container hosts sleep or cap RAM at 512 MB, so the ML models don't fit. It also drops k3s/Terraform/Ansible from the live path, which breaks resume accuracy. Kept as the fallback.
- *AWS 24/7*: not free. See ADR-009.

## ADR-002 — Async: Celery + Redis, progress via SSE
**Decision.** Celery workers with Redis as broker. Job state is persisted in Postgres (`jobs` table), and progress events go over Redis pub/sub to a FastAPI **SSE** endpoint. `acks_late=True`, `task_reject_on_worker_lost=True`, exponential-backoff retries, soft/hard time limits, and a dead-letter queue (`dlq`) for tasks that exhaust retries.
**Why SSE over WebSocket.** Progress only flows one way (server → client). SSE works over plain HTTP through Traefik, reconnects automatically (`Last-Event-ID`), and is simpler to test. If SSE drops, the UI falls back to polling `GET /jobs/{id}`.
**Rejected.** RQ/Arq (the resume says Celery). WebSockets (two-way channel we don't need).

## ADR-003 — Blueprint graph stored relationally (nodes + typed edges) in Postgres
**Decision.** `nodes` and `edges` tables. Traversal uses recursive CTEs with cycle guards and depth caps. pgvector lives in the same DB, on `nodes.embedding`.
**Why.** One datastore covers transactions (graph writes are atomic with job state), embeddings, and ordinary CRUD. Blueprints are small (~50–300 nodes), so CTE traversal takes milliseconds.
**Rejected.** Neo4j (another service, and the free tier is too small to self-host alongside everything else). Storing the blueprint as a JSONB document (can't index edges or traverse them in SQL).

## ADR-004 — LLM providers: Gemini (primary) → Groq (secondary) → cache → DemoProvider
**Context (checked 2026-11-26, see COSTS.md).**
- Gemini API free tier covers Flash / Flash-Lite models (e.g. `gemini-3.5-flash-lite`, `gemini-3.8-flash`). Google doesn't publish per-model free RPM/RPD; they show up in AI Studio. **Free-tier prompts may be used to improve Google products.** That's acceptable here because briefs are demo content, and the landing page says so. Gemini 2.5 models are being deprecated (requests re-routed from 2026-12-01), which is why model IDs are config.
- Groq free plan: production models `openai/gpt-oss-120b` / `openai/gpt-oss-20b` support **strict `json_schema`** structured output. The docs table shows roughly 30 RPM / 1K RPD / 8K TPM / 200K TPD (the docs label is ambiguous; verify in the console). Llama 3.x models are on Groq's deprecation list, so we avoid them.

**Decision.** `LLMProvider` protocol + adapters. Primary is Gemini (`gemini-3.5-flash-lite` by default, env-overridable), secondary is Groq `openai/gpt-oss-120b`, then the generation cache, then the deterministic `DemoProvider`. Pydantic validation with up to 2 repair retries. A per-provider circuit breaker sits in Redis.
**Why this order.** Gemini Flash-Lite has a larger context and a more generous free budget for long briefs. Groq is fast, and strict schemas make it a reliable second. The demo can never crash, because the last two links have no external dependency.
**Rejected.** OpenAI/Anthropic APIs (no free tier). Local LLM via Ollama on the VM (a usable 7B model needs about 5 GB RAM and is slow on 2 ARM cores; it would starve the rest of the stack).

## ADR-005 — ML models (CPU, loaded once per worker)
**Decision.**
- Embeddings: `sentence-transformers/all-MiniLM-L6-v2`: 22.7M params, 384-d, Apache-2.0.
- NLI: `cross-encoder/nli-deberta-v3-xsmall`: 70.8M params, Apache-2.0, label order `contradiction, entailment, neutral`.
- NLP: spaCy `en_core_web_sm`, for noun chunks, entities and actor/term extraction from the brief.
- Models are baked into the worker image at build time, so a pod never downloads them at startup.

All model pages were verified on Hugging Face on 2026-11-26. The exact spaCy model version gets pinned when it's installed in Phase 3.
**Rejected.** `nli-deberta-v3-small` (larger, little gain for short requirement sentences). `nli-MiniLM2-L6-H768` (82M, slightly bigger). An LLM-as-judge for contradictions (not deterministic, burns quota). ONNX/int8 is held in reserve and only used if measured memory is too high (it's planned for the small AWS instance, ADR-009).

## ADR-006 — Auth: JWT access + rotating refresh, Argon2id, project-scoped RBAC
**Decision.** 15-minute access JWT (HS256, `sub`, `exp`, `jti`) in memory on the client. 7-day refresh token in an httpOnly, Secure, SameSite=Strict cookie, stored hashed, **rotated on each use, with reuse detection that revokes the token family**. Roles `owner > editor > viewer` live per project in `project_members`, plus a global `is_admin`. Enforcement is a FastAPI dependency, never the frontend.
**Rejected.** Sessions in Redis (the resume says JWT). Storing tokens in localStorage (XSS exposure).

## ADR-007 — Frontend: React + TS + Vite, React Flow, TanStack Query, Tailwind
**Decision.** React Flow (`@xyflow/react`) for the graph, with dagre/ELK auto-layout. TanStack Query for server state. Small local state stays in React context. No Redux.
**Rejected.** Cytoscape.js (React Flow's custom node components are easier to make accessible and to style with Tailwind). Next.js (no SSR need; static SPA hosting is simpler).

## ADR-008 — TLS and domain: Traefik (bundled with k3s) + cert-manager + Let's Encrypt on a DuckDNS subdomain
**Decision.** Unless you own a domain, use a free DuckDNS subdomain (e.g. `specforge-sohum.duckdns.org`). DuckDNS has a TXT-record API, so DNS-01 works, but HTTP-01 through Traefik is simpler and is the default. cert-manager `ClusterIssuer` uses Let's Encrypt staging first, then prod.
**Rejected.** sslip.io/nip.io (IP-embedded hostnames look unprofessional, and Let's Encrypt rate limits are shared). Cloudflare Tunnel (works, but hides the ingress/TLS work the resume claims).

## ADR-009 — Target B (AWS): on-demand only, small instance, budget alarm
**Context (checked 2026-11-26).** New AWS accounts use a **credits model**: $100 at sign-up plus up to $100 more. A "Free plan" account is closed after 6 months. Free-tier-eligible types include `t3.micro`, `t3.small`, `t4g.micro`, `t4g.small`, `c7i-flex.large`, `m7i-flex.large`. Public IPv4 / Elastic IP costs **$0.005/h whether attached or idle** (~$3.60/month if left up), and that's drawn from credits. CloudWatch always-free covers 10 custom metrics, 10 alarms, 3 dashboards and 5 GB logs.
**Decision.** `t4g.small` (2 vCPU ARM, 2 GB) by default, so the same arm64 images work. Use a "lite" profile: worker concurrency 1, ONNX int8 models, 2 GB swap. `m7i-flex.large` (8 GB) is an optional `-var` for interviews. `make aws-up` / `aws-down`, an AWS Budget at $1 with email alerts, and a CloudWatch agent shipping container logs (kept within 5 GB) plus a dashboard and alarms within the free counts. You run it yourself. Nothing on AWS is left running.
**Rejected.** Running AWS as Target A (credits run out and the account closes). EKS (control plane costs ~$73/month).

## ADR-010 — Monitoring: in-cluster Prometheus + Grafana, UptimeRobot for external checks
**Decision.** Plain Prometheus and Grafana Deployments with a small retention (7 days), not the full kube-prometheus-stack (too heavy for 12 GB). Grafana dashboards are provisioned from JSON in the repo. External uptime uses the UptimeRobot free plan (50 monitors, 5-minute interval, commercial use allowed) with email alerts. Alertmanager handles in-cluster alerts by email.
**Rejected.** Grafana Cloud free (10k series, 14-day retention) is a fine alternative, but self-hosting is what the resume says. It stays documented as an option.

## ADR-011 — Images on GHCR, repo public, CI on GitHub-hosted runners
**Decision.** GHCR is free for public packages, and Actions standard runners are free for public repos. Multi-arch images are built with buildx + QEMU on amd64 runners, switching to native `ubuntu-24.04-arm` runners if they're confirmed free for public repos.
**Needs your OK:** making `sohumcs/specforge` public (ground rule 6).

## ADR-012 — PDF export with WeasyPrint (HTML → PDF)
**Decision.** Render the same Jinja HTML used for Markdown/HTML export, then convert it with WeasyPrint. This adds Pango libs to the API image. If image size or Trivy findings are a problem, switch to ReportLab (pure Python).

## ADR-013 — Local tooling on Windows: run `make`/Ansible from WSL Ubuntu
**Context.** This machine has Docker, Terraform, kubectl, gh, Python 3.13 and Node 22. `make` and Ansible aren't installed on Windows, and Ansible has no native Windows control node.
**Decision.** Document `make dev` for Linux/macOS/WSL (WSL Ubuntu is installed here) and provide a `scripts/dev.ps1` equivalent. Ansible runs from WSL. CI only lints and syntax-checks it (ADR-040 explains why CI never applies it).
**Update 2026-12-14.** The original laptop failed, and work moved to a new Windows 11 machine. That machine has CPU virtualization disabled in firmware, and both WSL2 and Docker Desktop need it, so it has to be switched on in the BIOS before `make dev`, Docker-based tests or Ansible can run there.

## ADR-014 — Sync SQLAlchemy 2.0 + psycopg 3, shared by API and workers
**Status:** Accepted · 2026-11-26 (Phase 2)
**Decision.** Sync sessions everywhere. FastAPI runs sync endpoints in its threadpool, and Celery tasks are sync, so the API and the workers share the same service functions (`app/services/*`), and those functions are tested once.
**Rejected.** Async SQLAlchemy + asyncpg. It's faster under very high concurrency, but it would need a second code path for Celery, and the demo's traffic doesn't need it.

## ADR-015 — RBAC: non-members get 404, under-privileged members get 403
**Status:** Accepted · 2026-11-26
**Decision.** `app/services/access.py` resolves node → blueprint → project, then checks the caller's role. Non-members get `404` so project IDs can't be probed. Members whose role is too low get `403 FORBIDDEN` with `details.required`. Admins bypass the check. `tests/test_rbac.py` runs a 14-action × 5-role matrix.

## ADR-016 — Change-impact as one recursive CTE over a "directed view" of edges
**Status:** Accepted · 2026-11-26
**Decision.** `app/services/graph.py::_WALK_SQL` first builds `directed(src,dst)`: forward edge types as stored, plus `threatens`/`depends_on` reversed. A recursive walk over that view carries a `path` array to cut cycles, with `max_graph_depth` (12) as a hard cap, and returns each node's *minimum* hop distance. Upstream trace is the same query with the two direction sets swapped. Stale-marking and the `change_events` row are written in the same transaction as the edit.
**Rejected.** Walking the graph in Python (N+1 queries). Postgres `CYCLE` clause (less obvious to readers than an explicit path array).

## ADR-017 — Staged generation (3 LLM calls) instead of one big call
**Status:** Accepted · 2026-11-26 (Phase 3)
**Context.** I measured Groq's free plan from its response headers: `x-ratelimit-limit-tokens: 8000` per minute and 1,000 requests/day. `gpt-oss` reasoning tokens count toward that. A whole blueprint (~55 nodes) needs more than 8K tokens in a single response.
**Decision.** Generate in three stages, each with its own small Pydantic schema: **requirements** (requirements, stories, risks) → **design** (modules, entities, APIs; sees a compact stage-1 summary) → **tests** (sees stories + APIs). Each stage is validated for shape (Pydantic) and meaning (`cross_reference_errors`: every `*_refs` must resolve). Problems go back to the model in a repair prompt, up to 2 times. If a stage exhausts every provider, the *whole* blueprint comes from the stale cache or the DemoProvider, so the stages can never be mixed inconsistently.
**Measured (2026-11-26).** Gemini `gemini-3.5-flash-lite`: 58 nodes in 18.6 s with 0 repairs. Groq `gpt-oss-120b`: full blueprint in 18.9 s, and one real repair round fired (Groq's own 400 `json_validate_failed`).
**Bonus.** Stage-level progress events, and in Phase 4 "regenerate subgraph" can re-run a single stage.

## ADR-018 — Celery worker uses the threads pool
**Decision.** `celery worker -P threads -c 2`. All threads share one in-memory copy of spaCy (and, from Phase 4, the sentence-transformer and NLI models). With prefork, every child process would load its own copy, which doesn't fit on the 12 GB VM. LLM calls are I/O-bound and model inference releases the GIL, so threads lose little throughput. It also works on Windows for local dev, where prefork doesn't.

## ADR-019 — Own Redis fixed-window limiter instead of slowapi
**Decision.** About 50 lines in `app/services/ratelimit.py`: `INCR` + `EXPIRE NX` in one pipeline. Limits apply per user, per IP and globally per day. The shared demo account is limited **per IP** (every recruiter shares one user ID), and the demo login is limited per IP too. Limits are checked only when a *new* job would start, so idempotent retries are free. If Redis is down the endpoint returns **503**, never unmetered access. 429 responses carry `Retry-After` and a friendly message pointing at the sample blueprints.
**Rejected.** slowapi. It's decorator-based per route, which makes the demo-account special case and "count only new jobs" awkward.

## ADR-020 — SSE progress = Redis pub/sub push + periodic DB resync
**Decision.** The worker writes each step to Postgres (the source of truth), then publishes it on `specforge:jobs:<id>`. The SSE endpoint sends the current DB state first, forwards pub/sub messages, re-reads the DB every 5 s in case a message was lost, sends a keep-alive every 15 s, and closes on a terminal status. If Redis is down it falls back to polling the DB every second. The frontend will use fetch-based SSE so it can send the bearer token.

## ADR-021 — Provider error taxonomy and circuit breaker
**Decision.** Adapters raise `ProviderUnavailable` (429/5xx/timeout → move to the next provider and open a Redis circuit for `max(Retry-After, 60 s)`), `ProviderBadOutput` (bad JSON/schema → repair) or `ProviderConfigError` (400/401/403 → skip). Gemini puts its wait time in the error body (`google.rpc.RetryInfo.retryDelay`) and the adapter reads it. A short wait (≤ 20 s) is slept through once before falling over. This was seen live: while I generated the 4 samples, Gemini hit its per-minute quota, the breaker opened, and Groq took over.

## ADR-022 — Contradictions = NLI proposes, polarity cue confirms
**Status:** Accepted · 2026-11-26 (Phase 4)
**Context.** I probed `cross-encoder/nli-deberta-v3-xsmall` before using it. It scored *"Patients can **book** appointments"* vs *"Patients can **cancel** appointments"* at **0.99 contradiction**: to an SNLI-trained model, two different events in one scene contradict. Raw NLI would flag every pair of sibling requirements.
**Decision.** Report a pair only if (1) it's on-topic (embedding cosine ≥ 0.45), (2) NLI P(contradiction) ≥ 0.80 in either direction, and (3) a **polarity cue** differs: a negation in exactly one statement, an antonym-prefix pair (`encrypted`/`unencrypted`), or conflicting numbers for the same unit (`300 ms` vs `2000 ms`). The cue filter also runs *before* NLI, so most pairs never reach the model. The issue is worded as "**may** contradict" and carries the NLI score and cue, so the user can judge it. False positives can be **dismissed**, and dismissals persist across re-verification via an issue fingerprint (`rule_code:sorted(node_ids)`).
**Evidence.** `tests/test_ml.py::test_book_vs_cancel_is_not_reported_although_nli_alone_says_contradiction`. On the 4 curated samples: 1 flag (college ERP, "upload/publish marks" vs "published marks never editable"), which is a legitimate question to raise.
**Rejected.** LLM-as-judge (not deterministic, costs quota). A larger NLI model (memory, and the same SNLI bias).

## ADR-023 — Duplicates via a pgvector self-join; HNSW for "similar nodes"
**Decision.** Embeddings are stored in `nodes.embedding vector(384)`. Duplicate search is one SQL self-join (`1 - (a.embedding <=> b.embedding)`) restricted to the same blueprint and node type: ≥ 0.90 → `DUP-001`, 0.80–0.90 → `DUP-002`. Tests are excluded, because test scenarios are legitimately similar. `GET /nodes/{id}/similar` uses `ORDER BY embedding <=> :vec LIMIT k`, which is served by the HNSW index. Only nodes with a NULL embedding (new or edited) are re-embedded, so repeat verification is cheap.
**Measured.** Paraphrase cosine 0.88 vs unrelated 0.06. On the 4 samples: 0 duplicate false positives at 0.80. ML verification takes ~0.3 s per 60-node blueprint once the models are loaded.

## ADR-024 — Fixes: deterministic where possible, LLM where language is needed
**Decision.** `app/services/fixes.py` maps each rule code to a fixer, and every fix runs in one transaction followed by a full re-verification (`score_before → score_after`).
- **Deterministic** (no quota): merge duplicates (re-point links, drop the duplicate ones), link orphans / APIs / modules to the *most similar* candidate by embedding (or by path-to-entity name match), add missing CRUD endpoints, normalise REST paths and entity names.
- **Generative** (small LLM call through the same fallback chain, with a template fallback): stories + tests for a requirement, tests for a story, Given/When/Then criteria, a missing NFR, risk mitigations.
- **Contradictions** require an LLM or a human. In demo mode the job fails with `FIX_NOT_POSSIBLE` and a clear message rather than inventing a resolution.

Mutating jobs (generate, fix, regenerate) are serialised per blueprint (`409 JOB_IN_PROGRESS`). Verify jobs can run alongside them.

## ADR-025 — Change impact is pruned semantically at module → API edges
**Context.** Live run on a 65-node blueprint: editing one requirement marked **45 nodes** stale, because the walk crossed story → module → *every* API the module exposes.
**Decision.** In the recursive CTE, a `module -exposes-> api` edge is followed only if the API's embedding has cosine ≥ 0.40 with the edited node's embedding. If either embedding is missing, the walk falls back to conservative (follow everything). Impact uses the *pre-edit* embedding, because the API process doesn't load ML models and an edit rarely changes a node's topic. Same edit after the change: **25 nodes**.
**Regenerate subgraph** sends the edited node plus its stale downstream nodes to the LLM and applies the updates by key. IDs, links and kanban status are preserved. In demo mode the nodes are marked reviewed.

## ADR-026 — /ready reports the worker but doesn't gate on it
**Decision.** Workers write a heartbeat (`{models_loaded, ts}`, 30 s TTL) to Redis every 10 s. `/ready` returns 503 only for DB/Redis failures, and *reports* worker and model state. If ML models aren't loaded yet, jobs simply wait in the queue. An API pod shouldn't leave the load balancer because a worker restarted. `/status` shows the same data for humans.

## ADR-027 — Report timestamps use clock_timestamp()
`now()` in Postgres is the *transaction* start time, so two reports written in one transaction tied and "latest report" was ambiguous. A test caught it. `quality_reports.created_at` now defaults to `clock_timestamp()` and is indexed (migration 0003).

## ADR-028 — SPA and API share one origin (proxy in dev, nginx in prod)
**Status:** Accepted · 2026-11-26 (Phase 5)
**Decision.** The browser only ever talks to one origin. In dev, Vite proxies `/api`, `/health`, `/ready` and `/docs` to FastAPI. In production, the frontend's nginx does the same proxying, behind Traefik. The refresh token is an httpOnly, `SameSite=Strict` cookie scoped to `/api/v1/auth`, and the 15-minute access token lives only in JS memory (never localStorage). On a 401 the client refreshes once, with the refresh shared across concurrent requests (`src/lib/api.ts`), then retries.
**Why.** There's no CORS preflight on every call, the cookie works without `SameSite=None`, and XSS can't steal a long-lived credential.

## ADR-029 — Graph layout: own layered layout instead of dagre/ELK
**Decision.** `src/features/graph/layout.ts` (~90 lines) puts node types in columns in trace order: risk | requirement | story | module | api | entity | test. It orders each column by the barycentre of each node's neighbours, using alternating down/up sweeps (the Sugiyama crossing-reduction heuristic). It's deterministic, there's no dependency, and a unit test shows it removes crossings that the naive order has.
**Rejected.** dagre (unmaintained fork, generic ranks ignore our type semantics). ELK (~1 MB of WASM/JS for a problem whose ranks we already know).

## ADR-030 — Progress over fetch-based SSE, with polling fallback
**Decision.** The native `EventSource` can't send an `Authorization` header, so `useJob` uses `@microsoft/fetch-event-source` with the bearer token. If the stream errors, it falls back to polling `GET /jobs/{id}` every 2 s. Together with the server's DB re-sync (ADR-020), progress always arrives.

## ADR-031 — Frontend toolchain pins
- **TypeScript 6.0, not 7.** `typescript-eslint` 8.x supports TS < 6.1, and the CI gate is `eslint` + `tsc`.
- **ESLint 9, not 10.** `eslint-plugin-jsx-a11y` (accessibility rules) supports up to ESLint 9.
- **React Flow v13**: dark mode follows the OS through CSS `light-dark()`, so the canvas is pinned with `forceColorMode="light"` (it rendered dark on a dark-mode machine in the first browser check).
- **Accessibility:** jsx-a11y lint, a skip link, visible focus rings, `prefers-reduced-motion`, ARIA tabs, labelled meters and progress bars, keyboard-sortable kanban (dnd-kit keyboard sensor, plus a status `<select>` on every card), and an **Outline** tab that gives a text alternative to the canvas.

## ADR-032 — The sandbox is seeded with verified samples and heals itself
**Decision.** `python -m app.seed` and the nightly Celery beat task (`specforge.reset_sandbox`, 03:00 UTC) wipe the shared sandbox and restore the 4 curated samples **with their quality reports**. If a visitor empties the sandbox, the next demo login restores the samples immediately and queues their verification. A recruiter clicking "Try it instantly" sees four complete, scored blueprints with no LLM call.

## ADR-033 — One backend image for every role; models baked in
**Status:** Accepted · 2026-11-26 (Phase 6)
**Decision.** `backend/Dockerfile` builds one image that runs as `api` (uvicorn), `worker` (celery), `beat`, `migrate` (alembic) or `seed`, depending on the command. A `models` build stage downloads MiniLM, the DeBERTa NLI model and spaCy once. The runtime sets `HF_HUB_OFFLINE=1`, so a pod never touches the network to start, and cold start doesn't depend on Hugging Face being up. torch comes from the **CPU-only** wheel index at a pinned version. Every other dependency is pinned in `requirements.lock` (`uv pip compile --universal`, one lock for amd64 + arm64), with the CUDA packages that PyPI torch would drag in excluded (`scripts/lock.sh`).
**Hardening.** Non-root (uid 10001), `read_only: true` root filesystem with a tmpfs `/tmp`, `cap_drop: [ALL]`, `no-new-privileges`. The image has a HEALTHCHECK, and compose overrides it per role.

## ADR-034 — The frontend container is also the reverse proxy
**Decision.** `nginx-unprivileged` (uid 101, port 8080) serves the built SPA and proxies `/api`, `/health`, `/ready`, `/docs`, `/openapi.json` to `api:8000` (`API_UPSTREAM`, templated by envsubst at start). It disables proxy buffering on the SSE route, sends security headers and a CSP, caches hashed assets immutably and never caches `index.html`. `/metrics` returns 404 publicly, because Prometheus scrapes the API service inside the cluster. The same container works in compose, Swarm and k3s.
**Two gotchas found on the first `compose up`:** (1) a root-owned `tmpfs` over `/etc/nginx/conf.d` stopped the uid-101 envsubst step from writing the config, so nothing listened on 8080. The tmpfs mounts are now `uid=101,gid=101`. (2) nginx doesn't inherit server-level `add_header` into a `location` that has its own `add_header`, so the security headers silently vanished on `/` and `/assets/`. They now live in `security-headers.conf`, which every such location includes. Duplicate copies coming from the API are dropped with `proxy_hide_header`.

## ADR-035 — Playwright e2e runs against the real compose stack
**Decision.** `frontend/e2e/` drives the stack as a user would: register → create project → generate (live SSE progress) → Quality → Fix with AI → edit requirement → impact banner → Regenerate affected → kanban → export MD + PDF. There's also the recruiter path ("Try it instantly" opens a verified sample in < 10 s) and **axe-core WCAG 2 A/AA checks** (no serious/critical violations) on the landing page and the workspace tabs. `make e2e-ci` sets `LLM_PROVIDERS=["demo"]`, so CI is deterministic and spends no quota. The same tests run with real keys locally.

## ADR-036 — CI gate: six jobs, SHA-pinned actions, per-module coverage
**Status:** Accepted · 2026-11-27 (Phase 7)
**Decision.** `.github/workflows/ci.yml` runs on every PR and every push to `main`:

| Job | Fails the build on |
|---|---|
| Backend | ruff, mypy `--strict`, bandit, `alembic check` (migrations match models), pytest, **each** core module < 80 % coverage (`scripts/coverage_gate.py`), pip-audit (lock + CPU torch) |
| Frontend | eslint (incl. jsx-a11y), tsc, vitest, `npm audit --audit-level=high`, production build |
| Secrets | gitleaks over the full git history |
| Images (backend, frontend) | docker build (GHA layer cache), Trivy: fixable HIGH/CRITICAL |
| E2E | Playwright (17 tests, axe WCAG A/AA) + API smoke test against `docker compose`, offline LLM |

**Supply chain.** In March 2026, 75+ tags of `aquasecurity/trivy-action` were force-pushed to a credential stealer (GHSA-69fq-xp46-6x23). Every third-party action here is therefore pinned to a **full commit SHA** (tag in a comment), mostly from immutable releases, and Dependabot proposes SHA bumps as reviewed PRs. The Trivy scanner is pinned to v0.76.2, a release from after the incident. The workflow token is `contents: read`, and checkouts use `persist-credentials: false`. I also declined to run `aquasec/trivy:latest` locally with the Docker socket mounted, because Trivy's Docker Hub images were also compromised in the same campaign.
**Why per-module coverage.** The total was 94 % while RBAC (`access.py`) sat at 79 %. An average hides exactly the module where a gap is most dangerous. The gate caught it, and new tests took it to 100 %.
**First run caught real issues.** 57 fixable HIGH/CRITICAL in a stale `nginx-unprivileged:1.29-alpine` base, plus one in Debian `libzstd1`. Fixed by moving to `1.31.7-alpine3.24` and applying `apk upgrade` / `apt-get upgrade` at build time. Run 2: 6/6 green.

## ADR-037 — Branch protection on main
**Decision.** `main` requires a pull request with **1 approving review** and all six CI checks passing on an up-to-date branch. Stale approvals are dismissed on new commits, conversations must be resolved, and force-pushes and deletion are blocked.
**Trade-off (solo repo).** GitHub doesn't let you approve your own PR, so `enforce_admins` is **off**: the repository owner can merge after CI is green. Everyone else, including Dependabot, must get a review. If a second maintainer joins, turn `enforce_admins` on.

## ADR-038 — Terraform state in OCI Object Storage (native `oci` backend)
**Status:** Accepted · 2026-12-14 (Phase 8)
**Context.** The previous development laptop died mid-project. Any state kept only on a laptop would have died with it, including Terraform state for a live VM.
**Decision.** The main Oracle stack uses Terraform's native **`oci` backend**. It locks state by writing a `.lock` object with `If-None-Match`, so two applies can't race. A tiny `bootstrap/` config with local state creates the **versioned** state bucket once. Losing that bootstrap state is harmless, because the bucket can be re-imported. Backend settings live in a git-ignored `backend.hcl`, and the API signing key stays in `~/.oci/config`.
**Rejected.** Local state (single point of failure). The S3-compatible backend (needs an extra Customer Secret Key). Terraform Cloud (another account, and a third party holding infra state).

## ADR-039 — Ephemeral public IP + DuckDNS refresh timer
**Decision.** The VM gets an **ephemeral** public IP. That IP survives reboots and stop/start and only changes if the instance is terminated. A systemd timer on the host calls the DuckDNS update API every 5 minutes without an `ip=` parameter, so DuckDNS records whatever address the request came from. A rebuilt VM fixes its own DNS.
**Rejected.** A reserved public IP. Oracle's Always Free page (checked 2026-12-14) doesn't list reserved IPs as Always Free, and ground rule 2 says not to assume. Updating DNS from Terraform was also rejected, because it couples state to a third-party API and needs the token on the laptop.

## ADR-040 — Deploy path: SSH tunnel + restricted ServiceAccount; secrets never leave the server
**Decision.**
- **k3s API (6443) is never public.** CD opens `ssh -L 6443:127.0.0.1:6443 deploy@host`. The `deploy` user has no shell (`nologin`), and its key is `restrict,port-forwarding,permitopen="127.0.0.1:6443"`. sshd repeats this in a `Match User deploy` block (`PermitOpen`, `ForceCommand nologin`, no TTY). The host key is pinned in a secret, so CI never trusts on first use.
- **CD's Kubernetes identity is the `deployer` ServiceAccount.** It is a namespaced Role that can apply the app's own kinds, watch rollouts and delete the migrate Job. It **cannot** read or write Secrets, exec into pods, or touch RBAC or other namespaces. A leaked GitHub secret therefore gives an attacker "redeploy SPECForge images", not "own the cluster".
- **The cluster generates its own secrets.** Ansible creates the DB password, JWT secret and Grafana password on the server with `openssl rand`. They never transit the laptop or GitHub. LLM keys are the only secrets that come from outside: they're read from the operator's shell environment and piped to `kubectl` with `no_log`. k3s encrypts Secrets at rest (`secrets-encryption: true`).
- **Firewall in two layers.** The OCI security list allows only 22/80/443 and ICMP 3/4. On the host, Oracle's iptables baseline stays: it ends in REJECT and protects the iSCSI/metadata rules Oracle tells you not to touch. Ansible only *inserts* accepts for 80/443 and the k3s pod/service CIDRs. We don't use ufw, because Oracle warns against it on these images. SSH is open to the world because GitHub-hosted runner IPs aren't fixed, so it's keys only, `MaxAuthTries 3`, and fail2ban.
- Namespaces enforce **Pod Security "restricted"**. Every pod runs non-root, with a read-only root FS where the image allows it, all capabilities dropped and RuntimeDefault seccomp. A default-deny **NetworkPolicy** opens only traefik→web→api, backend→postgres/redis and prometheus→metrics.
**Rejected.** Exposing 6443 with a token (one leaked token plus an internet-facing API server). Self-hosted runner on the VM (CI code would run on prod). Running Ansible from CI (would put an admin SSH key in GitHub).

## ADR-041 — TLS: HTTP-01 via Traefik, per-route HTTPS redirect, real client IPs
**Decision.** cert-manager `v1.21.3` comes from its pinned release manifest. Two ClusterIssuers (Let's Encrypt staging and prod) use the HTTP-01 solver on the `traefik` ingress class. The HTTP→HTTPS redirect is a Traefik **Middleware on the app's own route**, not an entrypoint-wide redirect, so cert-manager's challenge route on :80 is never redirected and renewals can't break. HSTS is a second middleware. Traefik's Service uses `externalTrafficPolicy: Local`, so klipper-lb doesn't SNAT visitors to the node IP. Without that, every visitor would share one per-IP rate-limit bucket.
**Rejected.** DNS-01 through DuckDNS (needs a cert-manager webhook and puts the DuckDNS token in the cluster).

## ADR-042 — Monitoring alerts: rules in Prometheus, e-mail through UptimeRobot
**Decision.** Prometheus `v3.17.0` (7-day / 4 GB retention) has alert rules for API or worker down, 5xx ratio, p95 latency, failing jobs, LLM fallbacks to demo, and containers near their memory limit. They show in Prometheus `/alerts` and on the provisioned Grafana `v13.4.0` dashboard. **E-mail** alerting is UptimeRobot, which checks the public site independently. Grafana isn't public: it's reached over an SSH tunnel.
**Rejected.** Alertmanager with SMTP. Free SMTP relays need yet another account and an app password stored in the cluster, and UptimeRobot already e-mails when the site is down, which is the alert that matters for a demo. This is the first thing to add if the project gets real users.

## ADR-043 — Backups: nightly pg_dump → OCI Object Storage via instance principal
**Decision.** A CronJob runs at 02:30 UTC. `pg_dump -Fc` runs in an init container and is checked with `pg_restore --list`. Then `rclone` uploads to the backups bucket and deletes objects older than 14 days. rclone authenticates as the VM's **instance principal**: a Terraform-managed dynamic group with a policy scoped to that one bucket. There is no storage key anywhere. `deploy/k8s/ops/restore.sh` lists backups and restores one: it scales the writers to 0, runs a one-off restore Job, then scales back up.
**Rejected.** An Object Storage lifecycle policy for retention (needs a tenancy policy for the Object Storage service itself). Customer Secret Keys with the S3 API (a static credential to leak and rotate).

## ADR-044 — CD: native per-arch builds, SHA-pinned releases, migrate first, roll back by SHA
**Decision.**
- CD runs only after **CI succeeded on `main`** (`workflow_run`), or by hand.
- Images build **natively** on `ubuntu-24.04` (amd64) and `ubuntu-24.04-arm` (arm64; free for public repos), are pushed by digest, and are merged into one multi-arch manifest tagged `:<sha>` and `:latest`, with SBOM and provenance attestations.
- Every release is a generated overlay pinning **the commit SHA**, never `:latest`. **Rollback** re-renders the previous SHA, applies it, and smoke-tests it again. The job still fails, so a rolled-back release shows red.
- The **migrate Job runs before any pod changes**. If it fails, nothing rolls out. Migrations must be backward compatible (expand → migrate → contract), because a rollback only rolls back pods.
- The **smoke test** (`backend/scripts/smoke_deploy.py`, stdlib only) checks TLS + HSTS, `/ready`, that `/api/v1/status` reports the *new* commit with a warm worker, and the demo login (< 10 s) into a populated sandbox. It spends no LLM quota. `workflow_dispatch` → `force_smoke_failure` demonstrates the rollback on demand.
- In k8s the API runs **one uvicorn process per pod** and scales by HPA (1–3). That also makes each pod's `/metrics` complete, because `prometheus_client` registries are per process.

## ADR-045 — Docker Swarm as the documented alternative deploy
**Status:** Accepted · 2026-12-15 (Phase 9)
**Decision.** `deploy/swarm/docker-stack.yml` runs the same multi-arch images as k3s; `deploy/swarm/deploy.sh` (or `make swarm-up`) initialises a single-node swarm, creates the secrets once and deploys. What it shows beyond compose:
- **Docker secrets, not env vars.** The DB password, `DATABASE_URL`, JWT secret and LLM keys are Swarm secrets, generated with `openssl` by the script and kept only in Swarm's encrypted Raft store. The app reads them as files from `/run/secrets` (pydantic-settings `secrets_dir`, a 3-line change; env vars still win, so compose and k8s are unchanged). Postgres uses `POSTGRES_PASSWORD_FILE`.
- **Safe rolling updates.** `update_config: order start-first, monitor 30s, failure_action rollback`: a new API task must pass its health check before an old one stops, and a failing update rolls itself back. Worker and beat use `stop-first` (two workers with loaded models don't fit; never two schedulers).
- **Network isolation.** Postgres and Redis live on an `internal` overlay network with no route out; only `web` publishes a port.
- **Migrations** are a one-shot service (`restart_policy: on-failure`) that retries until Postgres is up, because Swarm has no `depends_on`.
**First run caught a real gap:** the images on GHCR predated the secrets-file support, so every backend task refused to start with "JWT_SECRET must be set ... in production". That was the production guard (ADR-006) doing its job instead of booting with the dev secret.
**Rejected.** Swarm as Target A (k3s is what the resume claims and has NetworkPolicy, PSA and cert-manager). Swarm configs for nginx (the template is baked into the image already).

## ADR-046 — Target B on AWS: m7i-flex.large by default, local state, Learner-Lab aware
**Status:** Accepted · 2026-12-15 (Phase 9)
**Decision.** `infra/terraform/aws/` creates a VPC with one public subnet (no NAT gateway), a security group (22 from `ssh_ingress_cidrs`, 80/443), an EC2 instance with an **Elastic IP**, an encrypted 30 GB gp3 root volume and IMDSv2 only, an **S3** backup bucket (private, encrypted, versioned, 14-day expiry), a **least-privilege IAM role** (CloudWatch agent + that one bucket), **CloudWatch** log groups (3-day retention), a dashboard, three alarms (status check with EC2 auto-recover, CPU, memory) to an SNS e-mail topic, and an **AWS Budget** of $1 (50 % actual, 100 % forecast). Ansible adds the CloudWatch agent (memory/disk metrics, container and system logs), and `deploy-app.yml` deploys the same k8s manifests with a SHA-pinned release overlay, migrate Job and smoke test. `make aws-up` / `make aws-down` wrap it all.
- **Instance type.** ADR-009 planned `t4g.small` with an ONNX "lite" profile. With 2 GB, k3s + Postgres + the worker's two models don't fit, and ONNX conversion would be a second ML code path to maintain for a demo that runs a few hours. The default is now **`m7i-flex.large`** (2 vCPU, 8 GB), which is on the same free-tier-eligible list (paid from credits, roughly $0.10/hour). Variable validation only accepts free-tier-eligible types.
- **State is local.** The environment lives for hours and is destroyed the same day; every resource is tagged `Project=specforge` for clean-up if state is ever lost (docs/AWS.md).
- **Learner Lab.** AWS Academy accounts can't create IAM roles or Budgets: `existing_instance_profile = "LabInstanceProfile"` and `enable_budget = false` switch those off.
- **Backups** use the same CronJob as Target A: rclone's remote is now configured from a ConfigMap, `oracleobjectstorage` + instance principal on Oracle, `s3` + the instance role on AWS (hop limit 2 so pods reach IMDSv2).
**Rejected.** EKS (~$73/month control plane). RDS/ElastiCache (not free, and the point is the same k3s stack on both clouds). A remote S3 state backend (needs a bucket that outlives the environment).
