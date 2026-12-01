#!/usr/bin/env bash
# ADR 11: docs-rag is local only. Fails when docs-rag appears anywhere production is
# defined (the server Compose file, Ansible, the gateway and edge configuration), when a
# main local profile starts it without the opt-in overlay, when the overlay publishes it
# beyond loopback or routes it through the gateway, or when an API key is written into
# the overlay. Runs without Docker.
#   bash scripts/verify-rag-local-only.sh
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

# Production: the server profile, its deploy and the gateway never mention docs-rag.
production=(docker-compose.server.yml ansible nginx)
if hits=$(grep -rniE 'docs[-_]rag' "${production[@]}" 2>/dev/null); then
  fail "docs-rag appears in production configuration:"$'\n'"$hits"
fi

# The main local profiles start without it; it comes only with the opt-in overlay.
for profile in docker-compose.yml lightweight-docker-compose.yml; do
  if grep -niE 'docs[-_]rag' "$profile" >/dev/null; then
    fail "$profile mentions docs-rag; it belongs only in docker-compose.rag.yml"
  fi
done

overlay=docker-compose.rag.yml
[[ -f "$overlay" ]] || fail "$overlay is missing"
if [[ -f "$overlay" ]]; then
  # Every published port binds to loopback.
  while IFS= read -r port; do
    [[ "$port" =~ ^\"?127\.0\.0\.1: ]] || fail "$overlay publishes a port beyond loopback: $port"
  done < <(sed -n 's/^[[:space:]]*-[[:space:]]*\("\{0,1\}[0-9.]*:\{0,1\}[0-9]\{2,5\}:[0-9]\{2,5\}"\{0,1\}\)[[:space:]]*$/\1/p' "$overlay")
  grep -qE '"127\.0\.0\.1:8095:8095"' "$overlay" || fail "$overlay must publish docs-rag on 127.0.0.1:8095 only"
  # The key comes from the environment, never from the file.
  if grep -nE 'ANTHROPIC_API_KEY:[[:space:]]*[^$[:space:]]' "$overlay" | grep -v '\${ANTHROPIC_API_KEY:-}' >/dev/null; then
    fail "$overlay sets ANTHROPIC_API_KEY to a literal; it must be \${ANTHROPIC_API_KEY:-}"
  fi
  if grep -nE 'sk-ant-[A-Za-z0-9_-]{10,}' "$overlay" >/dev/null; then
    fail "$overlay contains something that looks like an Anthropic API key"
  fi
  # No other service of the stack depends on it.
  if grep -nE '^[[:space:]]+(gateway|edge|backend):' "$overlay" >/dev/null; then
    fail "$overlay changes a core service; it must only add docs-rag and its database one-shot"
  fi
fi

if [[ $failures -gt 0 ]]; then
  echo "$failures docs-rag local-only check(s) failed" >&2
  exit 1
fi
echo "docs-rag is local only: absent from production, opt-in, loopback-bound, no key in files"
