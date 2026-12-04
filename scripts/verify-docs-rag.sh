#!/usr/bin/env bash
# The opt-in docs assistant overlay (ADR 11, docs-site/docs/reference/DOCS_RAG.md) against the published image,
# keyless: every profile combination with docker-compose.rag.yml validates; `up` leaves
# docs-rag out; `docker compose run docs-rag` lists the knowledge base, searches it, answers in
# mock mode, speaks MCP over stdio, and without a key names ANTHROPIC_API_KEY.
#   bash scripts/verify-docs-rag.sh
set -Eeuo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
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

if "${compose[@]}" config --services | grep -qx docs-rag; then
  echo "docs-rag would start with \`up\`; it must stay behind its profile" >&2
  exit 1
fi
echo "ok: \`up\` leaves docs-rag out (profile docs-rag)"

run=("${compose[@]}" run --rm -T docs-rag)
"${compose[@]}" pull --quiet docs-rag

sources=$("${run[@]}" sources | grep -c '^- ')
[[ "$sources" -ge 9 ]] || { echo "expected the baked-in knowledge base, got $sources repositories" >&2; exit 1; }
echo "ok: sources ($sources repositories in the knowledge base)"

"${run[@]}" search EVENTS_TRANSPORT -k 3 | grep -F 'cite as [awesome-localstack/' >/dev/null
echo "ok: search EVENTS_TRANSPORT"

answer=$(RAG_MODE=mock "${run[@]}" ask --json "Which test card triggers 3-D Secure?")
[[ $(jq -r '.refused' <<<"$answer") == false && $(jq -r '.citations | length' <<<"$answer") -gt 0 ]] \
  || { echo "unexpected mock answer: $answer" >&2; exit 1; }
echo "ok: ask in mock mode ($(jq -r '.citations[0].citation' <<<"$answer"))"

mcp=$(printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"ci","version":"1"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"search_docs","arguments":{"query":"card-refund.requested","limit":2}}}' \
  | "${compose[@]}" run --rm -T docs-rag)
jq -rs '.[] | select(.id == 2) | .result.content[0].text' <<<"$mcp" | grep -F 'cite as [' >/dev/null \
  || { echo "unexpected MCP answer: $mcp" >&2; exit 1; }
echo "ok: MCP over stdio (docker compose run -T docs-rag)"

if missing=$("${run[@]}" ask "Which profile uses the broker transport?" 2>&1); then
  echo "docs-rag answered in llm mode without a key" >&2
  exit 1
fi
grep -F 'ANTHROPIC_API_KEY is not set' <<<"$missing" >/dev/null
echo "ok: ask without a key names ANTHROPIC_API_KEY"
