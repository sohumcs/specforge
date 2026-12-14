"""Post-deploy smoke test for the public site (CD runs it after every rollout).

    python scripts/smoke_deploy.py https://specforge-sohum.duckdns.org --expect-sha <commit>

It checks what a recruiter would hit first, without spending LLM quota (the
full generate -> verify -> impact flow is covered by Playwright in CI):

  1. HTTPS works with a valid certificate, HSTS is set, the SPA loads
  2. /ready is 200 (database + Redis reachable)
  3. /api/v1/status reports the commit we just deployed (old pods are gone)
     and a live worker with its ML models loaded
  4. the demo login answers in under 10 s and the sandbox has sample blueprints

Standard library only, so it runs on a bare CI runner. Exit code 0 = healthy.
`--force-fail` makes it fail on purpose, to demonstrate the automatic rollback.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import urllib.error
import urllib.request
from typing import Any

UA = {"User-Agent": "specforge-smoke/1"}


def fetch(
    url: str, method: str = "GET", token: str | None = None, timeout: float = 20
) -> tuple[int, dict[str, str], bytes]:
    headers = dict(UA)
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, method=method, headers=headers)  # noqa: S310
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:  # noqa: S310  # nosec B310
            return r.status, {k.lower(): v for k, v in r.headers.items()}, r.read()
    except urllib.error.HTTPError as e:
        return e.code, {k.lower(): v for k, v in e.headers.items()}, e.read()


def as_json(body: bytes) -> Any:
    return json.loads(body.decode())


class Smoke:
    def __init__(self) -> None:
        self.failures = 0

    def check(self, ok: bool, msg: str) -> bool:
        print(("  ok   " if ok else "  FAIL ") + msg, flush=True)
        if not ok:
            self.failures += 1
        return ok


def wait_for(predicate: Any, timeout: float, every: float = 5) -> Any:
    """Poll until predicate() returns a truthy value or the timeout passes."""
    deadline = time.monotonic() + timeout
    last: Any = None
    while time.monotonic() < deadline:
        try:
            last = predicate()
            if last:
                return last
        except (OSError, ValueError) as exc:  # network blips while pods settle
            last = exc
        time.sleep(every)
    return last


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("base_url")
    ap.add_argument("--expect-sha", default="", help="commit the site must report")
    ap.add_argument("--timeout", type=float, default=300, help="seconds to wait for convergence")
    ap.add_argument("--force-fail", action="store_true", help="fail on purpose (rollback demo)")
    args = ap.parse_args()
    base = args.base_url.rstrip("/")
    s = Smoke()
    print(f"smoke test: {base}", flush=True)

    # 1. Front door. urllib verifies the TLS certificate chain and hostname.
    try:
        code, headers, body = fetch(base + "/")
        s.check(code == 200 and b'id="root"' in body, f"GET / -> {code}, SPA shell served")
        if base.startswith("https://"):
            s.check("strict-transport-security" in headers, "HSTS header present")
    except urllib.error.URLError as exc:
        s.check(False, f"GET / failed: {exc.reason}")
        return 1

    # 2. Readiness (DB + Redis).
    code, _, body = fetch(base + "/ready")
    s.check(code == 200, f"/ready -> {code} {body[:120]!r}")

    # 3. The new version is the one answering, and the worker is warm.
    def status_converged() -> dict[str, Any] | None:
        code, _, body = fetch(base + "/api/v1/status")
        if code != 200:
            return None
        st: dict[str, Any] = as_json(body)
        sha_ok = not args.expect_sha or st.get("commit") == args.expect_sha
        worker = st.get("components", {}).get("worker", {})
        return st if sha_ok and worker.get("ok") and worker.get("models_loaded") else None

    st = wait_for(status_converged, args.timeout)
    if isinstance(st, dict):
        s.check(True, f"status: commit {st['commit'][:12]}, worker up, models loaded")
        s.check(st.get("environment") == "production", "running with ENVIRONMENT=production")
    else:
        code, _, body = fetch(base + "/api/v1/status")
        s.check(False, f"status never converged in {args.timeout:.0f}s: {body[:300]!r}")

    # 4. The recruiter path: one click into a populated sandbox.
    t0 = time.monotonic()
    code, _, body = fetch(base + "/api/v1/auth/demo", method="POST")
    elapsed = time.monotonic() - t0
    if s.check(code == 200, f"demo login -> {code} in {elapsed:.2f}s"):
        s.check(elapsed < 10, "demo login under 10 s")
        token = as_json(body)["access_token"]
        _, _, body = fetch(base + "/api/v1/projects", token=token)
        projects = as_json(body).get("items", [])
        if s.check(bool(projects), "sandbox project exists"):
            _, _, body = fetch(
                f"{base}/api/v1/projects/{projects[0]['id']}/blueprints", token=token
            )
            items = as_json(body).get("items", [])
            s.check(len(items) >= 1, f"sandbox has {len(items)} sample blueprint(s)")

    if args.force_fail:
        s.check(False, "--force-fail: failing on purpose to exercise the rollback")

    print(f"smoke test {'PASSED' if s.failures == 0 else f'FAILED ({s.failures})'}", flush=True)
    return 0 if s.failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
