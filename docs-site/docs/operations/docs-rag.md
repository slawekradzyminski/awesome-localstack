# Docs assistant

An opt-in overlay, `docker-compose.rag.yml`, adds `docs-rag`: Claude Code answers questions about
this stack with citations. It reads a knowledge base of every repository of the stack, at the
versions the stack runs. Use it from the CLI or as an MCP server, locally only, with your own
Anthropic API key.

```bash
docker compose -f lightweight-docker-compose.yml -f docker-compose.rag.yml \
  run --rm docs-rag ask "Which profile sends emails through Artemis?"
```

For testers it is a realistic LLM feature to test. Every answer exposes:
- citations, checked against the files that were read;
- refusals on out-of-scope questions;
- the documents consulted and the tool calls;
- tokens, cost and a trace id.

The full guide (key, CLI, MCP, keyless use, configuration) is the
[Docs assistant reference](../reference/DOCS_RAG.md); the decision is
[ADR 11](../reference/ARCHITECTURE_DECISIONS.md#adr-11-a-local-only-documentation-assistant).
