#!/usr/bin/env bash
# The opt-in docs RAG overlay (ADR 11, docs/DOCS_RAG.md) against the published image:
# every profile combination with docker-compose.rag.yml validates, and on the
# lightweight profile in mock mode (no key) docs-rag answers over HTTP, MCP (stdio)
# and the CLI, while llm mode without a key refuses to start. Runs in its own Compose
# project (docs-rag-verify), so a running awesome-light stack is left alone; only the
# host port 8095 must be free.
#   bash scripts/verify-docs-rag.sh
set -Eeuo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
export RAG_MODE=mock
export ANTHROPIC_API_KEY=
compose=(docker compose -p docs-rag-verify -f lightweight-docker-compose.yml -f docker-compose.rag.yml)

for files in \
  "lightweight-docker-compose.yml docker-compose.rag.yml" \
  "docker-compose.yml docker-compose.rag.yml" \
  "lightweight-docker-compose.yml docker-compose.broker.yml docker-compose.rag.yml" \
  "lightweight-docker-compose.yml docker-compose.chaos.yml docker-compose.tracing.yml docker-compose.rag.yml" \
  "docker-compose.yml docker-compose.chaos.yml docker-compose.tracing.yml docker-compose.rag.yml"; do
  args=()
  for file in $files; do args+=(-f "$file"); done
  docker compose "${args[@]}" config --quiet
  echo "ok: docker compose config ${files// / + }"
done

cleanup() {
  result=$?
  if [[ $result -ne 0 ]]; then
    "${compose[@]}" ps --all
    "${compose[@]}" logs --no-color --tail=100 postgres docs-rag-db docs-rag
  fi
  "${compose[@]}" down --volumes --remove-orphans >/dev/null 2>&1
  exit "$result"
}
trap cleanup EXIT

"${compose[@]}" pull --quiet postgres docs-rag-db docs-rag
# Only docs-rag and what it needs: postgres and the docs-rag-db one-shot.
"${compose[@]}" up -d --wait --wait-timeout 180 docs-rag

curl --fail --silent --show-error http://127.0.0.1:8095/health | grep -F '"UP"' >/dev/null
sources=$(curl --fail --silent --show-error http://127.0.0.1:8095/sources | jq '.sources | length')
[[ "$sources" -ge 9 ]] || { echo "expected the baked-in index, got $sources sources" >&2; exit 1; }
echo "ok: HTTP /health and /sources ($sources indexed repositories)"

top=$(curl --fail --silent --show-error --get http://127.0.0.1:8095/search \
  --data-urlencode 'q=EVENTS_TRANSPORT' --data-urlencode 'k=3' | jq -r '.hits[0].citation')
[[ "$top" == awesome-localstack/* ]] || { echo "unexpected top hit: $top" >&2; exit 1; }
answer=$(curl --fail --silent --show-error http://127.0.0.1:8095/ask -H 'content-type: application/json' \
  -d '{"question": "Which test card triggers 3-D Secure?"}')
[[ $(jq -r '.refused' <<<"$answer") == false && $(jq -r '.citations | length' <<<"$answer") -gt 0 ]] \
  || { echo "unexpected POST /ask: $answer" >&2; exit 1; }
echo "ok: HTTP /search ($top) and /ask in mock mode"

mcp=$(printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"ci","version":"1"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search_docs","arguments":{"query":"card-refund.requested","limit":2}}}' \
  | "${compose[@]}" run --rm -T --no-deps -e RAG_LOG=warn docs-rag mcp)
jq -rs '.[] | select(.id == 2) | .result.content[0].text' <<<"$mcp" | grep -F 'cite as [' >/dev/null \
  || { echo "unexpected MCP answer: $mcp" >&2; exit 1; }
echo "ok: MCP over stdio (docker compose run -T docs-rag mcp)"

"${compose[@]}" run --rm -T --no-deps -e RAG_LOG=warn docs-rag search "lightweight profile" -k 2 | grep -F '[awesome-localstack/' >/dev/null
echo "ok: CLI (docker compose run docs-rag search)"

if refused=$(RAG_MODE=llm "${compose[@]}" run --rm -T --no-deps docs-rag serve 2>&1); then
  echo "docs-rag served in llm mode without a key" >&2
  exit 1
fi
grep -F 'ANTHROPIC_API_KEY is not set' <<<"$refused" >/dev/null
echo "ok: llm mode without a key refuses to start and names ANTHROPIC_API_KEY"
