# SPECForge. Run from Linux/macOS/WSL. Windows PowerShell: scripts/dev.ps1 <target>.
#
#   make dev        build + start the whole stack, wait until healthy -> http://localhost:8080
#   make down       stop (keeps the database volume);  make clean  also deletes it
#   make logs       follow logs;  make ps  container status
#   make seed       reset the demo sandbox (samples + quality reports)
#   make e2e        Playwright end-to-end tests against the running stack
#   make test       backend (pytest) + frontend (vitest) unit tests
#   make lint       ruff + mypy + bandit + eslint + tsc

COMPOSE ?= docker compose
WEB_URL ?= http://localhost:8080
PY      ?= backend/.venv/bin/python
export GIT_SHA ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo dev)

.PHONY: dev up down clean logs ps seed wait smoke e2e e2e-ci test test-backend test-frontend lint db-up db-down \
        swarm-up swarm-down aws-up aws-down aws-deploy

dev: up wait
	@echo "SPECForge is up: $(WEB_URL)  (API docs: $(WEB_URL)/docs)"

up:
	$(COMPOSE) up -d --build

wait:
	@echo "waiting for $(WEB_URL)/ready ..."
	@for i in $$(seq 1 90); do \
	  curl -fsS $(WEB_URL)/ready >/dev/null 2>&1 && exit 0; sleep 2; \
	done; echo "stack did not become ready"; $(COMPOSE) ps; exit 1

down:
	$(COMPOSE) down

clean:
	$(COMPOSE) down -v

logs:
	$(COMPOSE) logs -f --tail=100

ps:
	$(COMPOSE) ps

seed:
	$(COMPOSE) run --rm seed

smoke:
	cd backend && $(abspath $(PY)) scripts/e2e_smoke.py $(WEB_URL)

e2e:
	cd frontend && (test -d node_modules || npm ci --no-audit --no-fund) \
	  && npx playwright install chromium && E2E_BASE_URL=$(WEB_URL) npx playwright test

# Deterministic run used by CI: offline DemoProvider, generous rate limits.
e2e-ci:
	LLM_PROVIDERS='["demo"]' GENERATE_LIMIT_PER_IP_HOUR=1000 GENERATE_LIMIT_PER_USER_HOUR=1000 \
	  DEMO_LOGIN_LIMIT_PER_IP_HOUR=1000 $(COMPOSE) up -d --build
	$(MAKE) wait
	$(MAKE) e2e

test: test-backend test-frontend

test-backend: db-up
	cd backend && $(abspath $(PY)) -m pytest --cov=app

test-frontend:
	cd frontend && npm test

lint:
	cd backend && $(abspath $(PY)) -m ruff check app tests scripts && $(abspath $(PY)) -m ruff format --check app tests scripts
	cd backend && $(abspath $(PY)) -m mypy app && $(abspath $(PY)) -m bandit -q -r app
	cd frontend && npm run lint && npm run typecheck

# Throwaway Postgres+pgvector and Redis for the backend unit tests (ports 5433/6380).
db-up:
	docker run -d --name specforge-pg -e POSTGRES_USER=specforge -e POSTGRES_PASSWORD=specforge \
	  -e POSTGRES_DB=specforge -p 5433:5432 pgvector/pgvector:pg16 2>/dev/null || docker start specforge-pg >/dev/null
	docker run -d --name specforge-redis -p 6380:6379 redis:7-alpine 2>/dev/null || docker start specforge-redis >/dev/null

db-down:
	docker rm -f specforge-pg specforge-redis

# --- Docker Swarm (documented alternative deploy, ADR-045) -------------------
swarm-up:
	deploy/swarm/deploy.sh

swarm-down:
	deploy/swarm/deploy.sh --down

# --- Target B: AWS, on demand (docs/AWS.md). Run from WSL/Linux. -------------
# Needs AWS credentials (~/.aws), and DUCKDNS_TOKEN + ACME_EMAIL exported.
AWS_TF      := terraform -chdir=infra/terraform/aws
AWS_ANSIBLE := cd infra/ansible && ANSIBLE_CONFIG=ansible.cfg ansible-playbook -i inventory/aws.ini

aws-up:
	$(AWS_TF) init -input=false
	$(AWS_TF) apply
	@echo "waiting for SSH on the new instance ..."
	@ip=$$($(AWS_TF) output -raw public_ip); for i in $$(seq 1 60); do \
	  ssh -o StrictHostKeyChecking=accept-new -o ConnectTimeout=5 -o BatchMode=yes ubuntu@$$ip true 2>/dev/null && break; \
	  sleep 5; done
	$(AWS_ANSIBLE) bootstrap.yml
	$(AWS_ANSIBLE) site.yml
	$(MAKE) aws-deploy
	@echo "Up: $$($(AWS_TF) output -raw url)   CloudWatch: $$($(AWS_TF) output -raw cloudwatch_dashboard)"
	@echo "Tear it down today:  make aws-down"

aws-deploy:
	$(AWS_ANSIBLE) deploy-app.yml

aws-down:
	$(AWS_TF) destroy
