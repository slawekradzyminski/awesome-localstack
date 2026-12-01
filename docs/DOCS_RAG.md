# Docs RAG assistant

`docs-rag` answers questions about this stack's documentation, with citations:
the docs here, the wiki, the Compose files and every service's README, contributor
guide and OpenAPI spec, at the versions the stack runs. It is an assistant for
students and a system under test for LLM-testing lessons. The decision is
[ADR 11](ARCHITECTURE_DECISIONS.md#adr-11-a-local-only-docs-rag-service); the
service is [docs-rag-rs](https://github.com/slawekradzyminski/docs-rag-rs).

It runs only on your machine, as an opt-in overlay, and never in production.

## Start it

Put your own Anthropic API key in the git-ignored `.env` file in this directory:

```bash
echo 'ANTHROPIC_API_KEY=sk-ant-...' >> .env
```

Then add the overlay to either local profile:

```bash
docker compose -f lightweight-docker-compose.yml -f docker-compose.rag.yml up -d
docker compose -f docker-compose.yml -f docker-compose.rag.yml up -d
```

Without a key, set `RAG_MODE=mock` (in `.env` or the shell): the service runs the
same retrieval and quotes the best chunks with their citations, without a model.
In `llm` mode without a key the HTTP service does not start and its log names
`ANTHROPIC_API_KEY`.

The overlay adds two containers: `docs-rag-db`, a one-shot that creates the
`docs_rag` database and role on the stack's PostgreSQL
(`postgres/docs-rag-database.sh`), and `docs-rag` on `127.0.0.1:8095`. The image
carries the index of the current release train and loads it on start.

## Three ways to ask

**HTTP**, on `http://127.0.0.1:8095` (no gateway route):

```bash
curl -s localhost:8095/ask -H 'content-type: application/json' \
  -d '{"question": "How does a card refund reach the payment service?"}' | jq
curl -s 'localhost:8095/search?q=EVENTS_TRANSPORT&k=5' | jq '.hits[].citation'
curl -s localhost:8095/sources | jq
```

`POST /ask` takes `{"question", "mode"?: "llm"|"mock", "strategy"?: "agentic"|"full-context"}`
and returns the answer with its citations, whether it was refused, the retrieved
chunks with scores, the tool calls, the token usage and a trace id.

**MCP**, so your own agent (Claude Code, Cursor) searches the docs and does the
reasoning. From this directory:

```bash
claude mcp add docs-rag -- docker compose -f lightweight-docker-compose.yml \
  -f docker-compose.rag.yml run --rm -T docs-rag mcp
```

Tools: `search_docs`, `read_document`, `list_sources` (no key needed) and `ask`
(this service's own answer; needs the key in `llm` mode).

**CLI**:

```bash
alias lsrag='docker compose -f lightweight-docker-compose.yml -f docker-compose.rag.yml run --rm docs-rag'
lsrag ask "Which test card triggers 3-D Secure?"
lsrag search "card-refund.requested"
lsrag ask --json "..."   # the whole answer object
```

## How it answers

- **Agentic (default).** Claude gets `search_docs`, `read_document` and
  `list_sources` and may search several times (up to six rounds) before it
  answers.
- **Full-context** (`"strategy": "full-context"` or `RAG_STRATEGY`). The whole
  corpus in one cached prompt, no tools: the baseline to compare retrieval
  against. Costly: hundreds of thousands of input tokens per question.
- Every claim must cite `[repo/path#heading@version]`. Citations to chunks the
  conversation never retrieved are dropped; an answer left without a supported
  citation becomes a refusal that names the sources searched.

## Configuration

| Variable | Default | Meaning |
| --- | --- | --- |
| `ANTHROPIC_API_KEY` | empty | Your key, from `.env` only; never logged |
| `RAG_MODE` | `llm` | `llm` or `mock` |
| `RAG_MODEL` | `claude-sonnet-5-5` | The answering model |
| `RAG_LOG` | `info` | Log level (logs go to stderr) |
| `DOCS_RAG_DB_PASSWORD` | `local-docs-rag-db-password` | Password of the `docs_rag` role |

The service also reads `RAG_STRATEGY`, `RAG_EFFORT`, `RAG_MAX_ROUNDS`,
`RAG_TOP_K` and `RAG_CITATION_CHECK`; see the
[docs-rag-rs README](https://github.com/slawekradzyminski/docs-rag-rs#answers).

## Costs and privacy

You pay for your own questions. An agentic answer with the default model costs a
few cents; the full-context strategy costs far more. The service sends the
question and the retrieved documentation to the Anthropic API, nothing else from
your machine. The index holds documentation and specs only: never `.env` files,
secrets or Vault configuration.

## Local only

`scripts/verify-rag-local-only.sh` (CI) fails when docs-rag appears in
`docker-compose.server.yml`, Ansible or the gateway configuration, when a main
profile starts it without the overlay, when the overlay publishes a port beyond
loopback, or when a key is written into a Compose file.

## Keeping the index current

The index is built from `corpus.toml` in docs-rag-rs: each repository at the
image tag the release train pins, awesome-localstack itself at a commit. After a
release train, bump `corpus.toml`, publish a new docs-rag-rs image and pin it in
`docker-compose.rag.yml`.
