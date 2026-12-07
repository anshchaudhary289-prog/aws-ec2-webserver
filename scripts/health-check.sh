#!/usr/bin/env bash
# Health-check the web server deployment on this instance.
#
# Runs four independent checks and prints PASS / FAIL / SKIP for each:
#   1. nginx service is active
#   2. Something is listening on port 80
#   3. http://127.0.0.1/ serves this deployment's page (marker text)
#   4. Public IP from the EC2 metadata endpoint answers on port 80
#      (SKIP when not running on EC2, or when metadata has no public IP)
#
# Exit code: 0 when every non-skipped check passes, 1 otherwise —
# so it can be wired into cron, CI or a monitoring script.
#
# Usage (on the instance):
#   chmod +x scripts/health-check.sh
#   ./scripts/health-check.sh
set -uo pipefail

MARKER="Deployed on AWS EC2"
FAILURES=0

pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; FAILURES=$((FAILURES + 1)); }
skip() { echo "SKIP  $1"; }

echo "== Web server health check =="

# 1. nginx service
if command -v systemctl >/dev/null 2>&1 && systemctl is-active --quiet nginx 2>/dev/null; then
  pass "nginx service is active"
else
  fail "nginx service is not active (try: systemctl status nginx)"
fi

# 2. Port 80 listening
if command -v ss >/dev/null 2>&1; then
  if ss -ltn 2>/dev/null | grep -q ':80 '; then
    pass "port 80 is listening"
  else
    fail "nothing is listening on port 80"
  fi
else
  skip "port 80 check (ss not available)"
fi

# 3. Local page serves the expected marker
BODY="$(curl -fsS -m 5 http://127.0.0.1/ 2>/dev/null || true)"
if [[ -n "$BODY" && "$BODY" == *"$MARKER"* ]]; then
  pass "local page serves the expected content"
elif [[ -n "$BODY" ]]; then
  fail "port 80 responds, but the page is not this deployment's page"
else
  fail "no response from http://127.0.0.1/"
fi

# 4. Public reachability via EC2 metadata (IMDSv2 first, IMDSv1 fallback)
IMDS="http://169.254.169.254/latest"
TK_HDR="X-aws-ec2-metadata-token"
PUBLIC_IP=""
TK="$(curl -fsS -m 2 -X PUT -H "${TK_HDR}-ttl-seconds: 60" "$IMDS/api/token" 2>/dev/null || true)"
if [[ -n "$TK" ]]; then
  PUBLIC_IP="$(curl -fsS -m 2 -H "$TK_HDR: $TK" "$IMDS/meta-data/public-ipv4" 2>/dev/null || true)"
fi
if [[ -z "$PUBLIC_IP" ]]; then
  PUBLIC_IP="$(curl -fsS -m 2 "$IMDS/meta-data/public-ipv4" 2>/dev/null || true)"
fi

if [[ -n "$PUBLIC_IP" ]]; then
  if curl -fsS -m 5 "http://${PUBLIC_IP}/" >/dev/null 2>&1; then
    pass "public IP ${PUBLIC_IP} answers on port 80"
  else
    fail "public IP ${PUBLIC_IP} does not answer on port 80 (check the Security Group allows TCP 80 from 0.0.0.0/0)"
  fi
else
  skip "public check (no public IP from metadata — not on EC2?)"
fi

echo
if [[ "$FAILURES" -eq 0 ]]; then
  echo "All checks passed."
  exit 0
else
  echo "${FAILURES} check(s) failed."
  exit 1
fi
