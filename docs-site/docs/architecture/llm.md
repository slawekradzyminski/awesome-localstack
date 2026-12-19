# LLM integration

The shop has an **LLM** section (`/llm` in the frontend) with three modes:
**Generate** (one prompt, one answer), **Chat** (a conversation) and
**Chat + Tools** (the model may call functions that read the product
catalog). The API behind them is served by **llm-service**, a small Rust
service split out of the backend with no visible change. This page explains
where the model actually runs in each profile, what the mock is, and how a
tool call works.

## The short version

- The browser never talks to a model. It calls `/api/v1/ollama/...`; the
  gateway sends exactly the four Ollama endpoints to **llm-service** (port
  4007), which forwards the request to whatever answers at `OLLAMA_BASE_URL`.
  Any other `/api/v1/ollama/...` path still reaches the backend.
- llm-service has no database. It checks your token, reads your system
  prompts and the catalog, and records the traffic log through the backend's
  internal API with its own service token
  ([LLM service contract](../reference/LLM_SERVICE_CONTRACT.md)).
- The model address speaks the **Ollama API** (`/api/generate`, `/api/chat`).
  llm-service does not know or care whether a real model or a mock is behind it.
- Only the **full** profile runs a real model. Lightweight, the stable
  production host and the sandbox all use **ollama-mock**, a small service
  that replays scripted answers.

## Which model answers, per profile

| Profile | `OLLAMA_BASE_URL` | What answers |
| --- | --- | --- |
| Lightweight | `http://ollama-mock:11434` | ollama-mock (scripted) |
| Full | `http://ollama-dmr-adapter:11434` | A real model in Docker Model Runner on your machine |
| Full + `docker-compose.model-mock.yml` | `http://ollama:11434` | ollama-mock, for machines without Docker Model Runner |
| Production, `awesome.byst.re` | `http://ollama-mock:11434` | ollama-mock |
| Production, `aitesters.byst.re` | `http://ollama-mock:11434` | ollama-mock |

Production uses the mock on purpose: the server has one vCPU and no GPU, a
real model would cost money per request, and answers that change every time
cannot be asserted in a test.

=== "Lightweight and production"

    ```mermaid
    flowchart TB
        B[Browser] --> G[gateway]
        G -->|/api/v1/ollama/...| L[llm-service]
        L -->|internal API| BE[backend]
        L -->|Ollama API| M[ollama-mock]
    ```

=== "Full profile"

    ```mermaid
    flowchart TB
        B[Browser] --> G[gateway]
        G -->|/api/v1/ollama/...| L[llm-service]
        L -->|internal API| BE[backend]
        L -->|Ollama API| A[ollama-dmr-adapter]
        A -->|OpenAI API| D[Docker Model Runner]
        D --> L[local model]
    ```

## The real model (full profile)

Docker Model Runner runs models on the host, outside the Compose network,
and is reached at `model-runner.docker.internal`. Compose declares it in a
top-level `models:` block:

| Setting | Value |
| --- | --- |
| Model | `${OLLAMA_MODEL}`, default `hf.co/prism-ml/Bonsai-27B-gguf:Q1_0` |
| Context window | 8192 tokens |
| Enable once | `docker desktop enable model-runner` |

Model Runner exposes an Ollama-compatible API, but it ignores two things the
app needs: turning off "thinking" (`think: false`) and returning token
probabilities (`logprobs`). **ollama-dmr-adapter** is a small Python proxy
(in `ollama-dmr-adapter/` of this repository) that rewrites only those
requests into llama.cpp's OpenAI-style API and translates the answers back.
Every other request passes through unchanged.

Expect real-model behaviour here: answers differ between runs, the first
token can take many seconds, and a small quantised model can be wrong.

## The mock: ollama-mock

[ollama-mock-rattle](https://github.com/slawekradzyminski/ollama-mock-rattle) is a
small service written in [Rattle](https://github.com/anthropics/rattle), a
Rust-like language whose builds prove memory safety down to the x86 machine
code. It replaced the Rust port
([ollama-mock-rs](https://github.com/slawekradzyminski/ollama-mock-rs)) with
byte-identical responses ([ADR 13](../reference/ARCHITECTURE_DECISIONS.md#adr-13-the-ollama-mock-is-written-in-rattle)). It implements the same Ollama endpoints and returns
**deterministic, scripted** answers. It exists so that UI and API tests of
the LLM features are fast, free and repeatable.

How it chooses an answer:

1. It takes the prompt (Generate) or the newest user message that matches a
   scenario (Chat), trims it and lower-cases it.
2. It looks for a scenario with exactly that text in its scenario files.
3. Found: it streams that scenario's answer one model-like token at a time
   (`" plan"`, `":"`, `"3"`: the space travels with the next word, punctuation
   and digits stand alone), with a short fixed delay between chunks, so the
   UI looks like a real model typing.
4. Not found: it answers with a message that lists every supported prompt.
   It never invents text.

The model name defaults to `qwen3.5:2b`. The mock also accepts the models in
`OLLAMA_MOCK_MODELS` (a name without a tag means `:latest`) and echoes the
name you sent; any other model gets 404 `{"error":"model 'x' not found"}`,
like real Ollama.
"Thinking" chunks are sent only when the request has `"think": true`.

### Prompts the mock understands

| Mode | Prompt (case does not matter) | Tools it calls |
| --- | --- | --- |
| Generate | Summarize the release plan | — |
| Generate | Provide a motivational quote | — |
| Generate | Walk me through the streaming demo for /api/generate | — |
| Chat | Give me a quick status update on the Ollama mock | — |
| Chat | How do I switch the backend to this mock? | — |
| Chat | What limitations should I expect from the mock? | — |
| Chat | Narrate the full streaming timeline for this mock | — |
| Chat + Tools | What iphones do we have available? Tell me the details about them | `list_products`, `get_product_snapshot` |
| Chat + Tools | What Beauty products do we have available? | `list_products` |
| Chat + Tools | Do we have any smart home devices in stock? | `list_products`, `get_product_snapshot` |
| Chat + Tools | List the laptops under $1500. | `list_products` |
| Chat + Tools | What gaming accessories can you recommend? | `list_products` |
| Chat + Tools | Show me the streaming timeline when a tool call is involved | `list_products`, `get_product_snapshot` |
| Chat + Tools | Walk me through a two-step catalog lookup where you narrate between tool calls | `list_products`, `get_product_snapshot` |

The list comes from the mock's scenario files
(`scenarios/*.json` in the ollama-mock-rattle repository).

## Tool calling ("Chat + Tools")

A model cannot read the database. Instead, the request lists **tools** (name,
description, JSON schema of the arguments). The model may answer with a
**tool call** instead of text; llm-service runs that function against the
real catalog (read from the backend's internal API), appends the result to the conversation and asks the model
again. This repeats until the model answers with text, at most
8 rounds (`OLLAMA_MAX_TOOL_CALL_ITERATIONS`).

| Tool | What llm-service returns |
| --- | --- |
| `list_products` | Products, optionally filtered by `category` and `inStockOnly`; `limit` 25 by default, at most 100 |
| `get_product_snapshot` | One product (by `productId` or exact `name`) with price and stock |

`GET /api/v1/ollama/chat/tools/definitions` returns the exact schemas.

```mermaid
sequenceDiagram
    autonumber
    participant UI as Browser
    participant L as llm-service
    participant BE as backend
    participant M as Model or mock
    UI->>L: POST /api/v1/ollama/chat/tools
    L->>BE: token check and system prompts (internal API)
    Note over L: Adds your system prompts
    L->>M: /api/chat with tools
    M-->>L: tool call list_products
    L->>BE: product summaries (internal API)
    L-->>UI: tool call and tool result
    L->>M: /api/chat with the result added
    M-->>L: final answer, token by token
    L-->>UI: answer, token by token
```

The browser sees every step: the tool call, the tool result and the final
answer all arrive in the same stream. With the mock, the **tool results are
real** (they come from the backend's database); only the model's words are
scripted.

## Your system prompts

Each user has two **system prompts**, stored by the backend, that
llm-service puts in front of every conversation before sending it to the model:

| Endpoint | Used by |
| --- | --- |
| `GET`/`PUT /api/v1/users/chat-system-prompt` | Chat and Chat + Tools |
| `GET`/`PUT /api/v1/users/tool-system-prompt` | Chat + Tools only (added after the chat prompt) |

llm-service removes an older copy of the prompt from the history first, so
it never appears twice. With the mock, changing the prompt changes nothing
in the answer; with the real model it does.

## Endpoints and limits

| Endpoint | Body | Response |
| --- | --- | --- |
| `POST /api/v1/ollama/generate` | `model`, `prompt`, `think`, `options` | stream of `GenerateResponseDto` |
| `POST /api/v1/ollama/chat` | `model`, `messages`, `think`, `options` | stream of `ChatResponseDto` |
| `POST /api/v1/ollama/chat/tools` | as chat, plus `tools` | stream of `ChatResponseDto` |
| `GET /api/v1/ollama/chat/tools/definitions` | — | JSON list |

- All require a bearer token.
- **Chat is stateless:** the server keeps no conversation. The browser
  resends the whole history on every request.
- **Rate limit** per signed-in user, counted over 5 minutes: 4000 requests
  on `awesome.byst.re`, 200 on `aitesters.byst.re`; above it `429`. Rate
  limiting is switched off in the local profiles.
- **Errors before the first chunk** (unknown model, invalid body, model
  down) come back as a normal JSON error with the upstream status. **Errors
  after streaming started** can only end the stream early; the status is
  already `200`.
- llm-service waits up to 5 minutes for the model (connect timeout 5 s).

How the stream itself travels to the browser is explained in
[Streaming and WebSockets](realtime.md).

## Test ideas

| Scenario | Expected |
| --- | --- |
| Send a supported prompt twice (mock) | identical answers, same chunks |
| Send an unsupported prompt (mock) | `200`, answer lists the supported prompts |
| Generate with `think: true` vs `false` | thinking chunks only with `true` |
| Chat + Tools: "List the laptops under $1500." | a `list_products` call, then an answer, both in one stream |
| Call `/chat/tools` with an empty `tools` array | no answer is streamed ("At least one tool definition is required") |
| 201 requests within 5 minutes on `aitesters.byst.re` | the 201st is `429` |
| No token | `401` |
| Stop `ollama-mock`, send a prompt | the request fails and the UI shows an error; note the status you get |
| Stop `llm-service`, send a prompt | the gateway answers `502`; the rest of the shop keeps working |
| `GET /api/v1/ollama/unknown` | answered by the backend (`401` or `404`), not llm-service |
| Full profile: same prompt twice | different answers — assert on structure, not text |
