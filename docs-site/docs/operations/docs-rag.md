# Docs RAG assistant

An opt-in overlay, `docker-compose.rag.yml`, adds `docs-rag`: a service that
answers questions about this stack's documentation with citations, over HTTP
(`127.0.0.1:8095`), MCP and a CLI. It runs only locally, with your own Anthropic
API key, or keyless in mock mode.

```bash
docker compose -f lightweight-docker-compose.yml -f docker-compose.rag.yml up -d
curl -s localhost:8095/ask -H 'content-type: application/json' \
  -d '{"question": "Which profile uses the broker transport?"}' | jq .answer
```

For testers it is a realistic LLM feature to test: retrieval quality,
groundedness, citation checking, refusals on out-of-scope questions, token
usage and trace ids are all observable in every answer.

The full guide (setup, MCP, CLI, configuration, costs) is the
[Docs RAG reference](../reference/DOCS_RAG.md); the decision is
[ADR 11](../reference/ARCHITECTURE_DECISIONS.md#adr-11-a-local-only-docs-rag-service).
