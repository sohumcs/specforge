#!/usr/bin/env bash
# Deploy SPECForge to Docker Swarm (ADR-045).
#
#   deploy/swarm/deploy.sh           # init swarm if needed, create secrets once, deploy
#   deploy/swarm/deploy.sh --down    # remove the stack (secrets and the DB volume stay)
#
# Secrets are generated here with openssl and stored only in Swarm's encrypted
# Raft log; they are never written to disk in the repo. LLM keys are taken from
# GEMINI_API_KEY / GROQ_API_KEY in your environment if set (empty otherwise:
# the app then answers from the cache + DemoProvider).
set -euo pipefail

stack=specforge
here="$(cd "$(dirname "$0")" && pwd)"

if [ "${1:-}" = "--down" ]; then
  docker stack rm "$stack"
  exit 0
fi

if [ "$(docker info --format '{{.Swarm.LocalNodeState}}')" != "active" ]; then
  echo "==> docker swarm init"
  docker swarm init >/dev/null
fi

secret() { # name value  (created once; Swarm secrets are immutable)
  if docker secret inspect "${stack}_$1" >/dev/null 2>&1; then
    echo "    ${stack}_$1 exists"
  else
    # Trailing newline: Swarm rejects empty secrets, and both pydantic and the
    # Postgres entrypoint strip it (an unset LLM key reads as "not configured").
    printf '%s\n' "$2" | docker secret create "${stack}_$1" - >/dev/null
    echo "    ${stack}_$1 created"
  fi
}

echo "==> secrets"
if ! docker secret inspect "${stack}_postgres_password" >/dev/null 2>&1; then
  pw="$(openssl rand -hex 24)"
  secret postgres_password "$pw"
  secret database_url "postgresql+psycopg://specforge:${pw}@postgres:5432/specforge"
  unset pw
else
  echo "    ${stack}_postgres_password exists"
fi
secret jwt_secret "$(openssl rand -hex 32)"
secret gemini_api_key "${GEMINI_API_KEY:-}"
secret groq_api_key "${GROQ_API_KEY:-}"

echo "==> docker stack deploy"
docker stack deploy --detach=true -c "$here/docker-stack.yml" "$stack"

echo "==> waiting for http://localhost:${WEB_PORT:-8080}/ready"
for _ in $(seq 1 120); do
  if curl -fsS "http://localhost:${WEB_PORT:-8080}/ready" >/dev/null 2>&1; then
    docker stack services "$stack"
    echo "SPECForge is up on Swarm: http://localhost:${WEB_PORT:-8080}"
    exit 0
  fi
  sleep 5
done
docker stack ps "$stack" --no-trunc | head -40
echo "stack did not become ready in 10 minutes" >&2
exit 1
