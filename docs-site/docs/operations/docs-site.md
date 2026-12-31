# This documentation site

## How it is built

| Part | Choice |
| --- | --- |
| Generator | MkDocs 1.6 with the Material theme (search, dark mode, Mermaid, tabs) |
| Sources | `docs-site/docs/`: the wiki pages, and under `reference/` the detailed contracts, runbooks and release history |
| Python pins | `docs-site/requirements.txt` (exact versions) |
| Mermaid | `mermaid.min.js` 11.17.2, downloaded at image build time with a pinned SHA-256 and served by the site itself (no CDN at view time); no web fonts are loaded. The site makes no third-party requests (the GitHub link in the footer is a plain link) |
| Image | `docs-site/Dockerfile`: `python:3.13-slim` builds with `mkdocs build --strict`, `nginx:1.31.11-trixie` serves `/docs/` (both pinned by digest) |
| Runtime | nginx with one worker, `mem_limit: 32m`, healthcheck on `/docs/`; pages are sent with `Cache-Control: no-cache` so a rebuilt wiki shows up at once, assets are cached for 7 days |

Pages link to files outside `docs-site/docs/` (Compose files, scripts, Ansible)
with full GitHub URLs: the strict build rejects relative links that leave the
docs directory.

## Routing

The `docs` service listens on port 80 inside the Compose network and serves
the site under `/docs/`. Every gateway server block (local, `awesome.byst.re`,
`aitesters.byst.re`) proxies `/docs/` to it through
`set $docs_upstream http://docs:80;`, so the gateway still starts — and the
shop keeps working — when the docs container is missing; only `/docs/` then
answers `502`. `/docs` redirects to `/docs/`.

## Deployment choice: build on deploy

The image is **built from the repository on the target machine** instead of
being published to a registry:

- It contains only static files derived from this repository, so a registry
  release would add a publishing workflow and a digest bump for every
  documentation edit without adding safety.
- It follows the rule already used for `ollama-dmr-adapter`: a Compose service
  with a `build` section and an `image` ending in `:local` is exempt from
  digest pinning in `scripts/verify-image-pins.py`. Its **base images** are
  pinned by digest, and `verify-image-pins.py` checks `docs-site/Dockerfile`
  too.
- The deploy targets first build the image on the laptop
  (`make deploy-preflight`), so a strict-mode failure never reaches the server.
- Ansible mirrors `docs-site/` to the server (pages the repository
  tracked and deleted are deleted there too) and runs `docker compose build docs` before
  any service is stopped, then `docker compose up`; the `verify` role then
  checks that the running container uses the freshly built image ID and that
  `/docs/` returns `200` directly and through both public hosts.

The build needs PyPI and jsDelivr access from the build host and takes well
under a minute after the first run (the dependency layer is cached).

## Working on the docs

```bash
python3 -m venv .venv && .venv/bin/pip install -r docs-site/requirements.txt
.venv/bin/mkdocs serve -f docs-site/mkdocs.yml          # http://127.0.0.1:8000/docs/
.venv/bin/mkdocs build --strict -f docs-site/mkdocs.yml # what CI runs
```

Diagrams render in `mkdocs serve` only after the Mermaid file exists locally:

```bash
curl -fsSL -o docs-site/docs/assets/javascripts/mermaid.min.js \
  https://cdn.jsdelivr.net/npm/mermaid@11.17.2/dist/mermaid.min.js
```

(the file is git-ignored). To test the container exactly as deployed:

```bash
docker build -t awesome-localstack/docs:local docs-site
docker run --rm -p 8090:80 awesome-localstack/docs:local   # http://localhost:8090/docs/
```

The strict build fails on broken internal links and anchors, but not on a page
that does not *render*: a Mermaid diagram with a syntax error is shown as raw
source, and Markdown that Python-Markdown misreads (a table split by a blank
line) is shown as literal text. The full check covers both:

```bash
make docs-verify    # = scripts/verify-docs-site.sh
```

It builds the image, smoke-tests the nginx routes, then runs
`docs-site/tests/verify_rendered_docs.py`, which opens every page in the
sitemap in Chromium (Playwright, pinned in `docs-site/tests/requirements.txt`)
and fails when a Mermaid diagram does not parse with the site's own
`mermaid.min.js` or is left unrendered, when the article text still contains
Markdown syntax (`**`, `[text](url)`, `| table |` rows, `#` headings, `!!!`,
code fences), or when a page logs a JavaScript error. Pages left out of the
sitemap (the bug-mode trainer pages) are not checked. It can also check
another running copy: `python3 docs-site/tests/verify_rendered_docs.py
http://localhost:8081/docs/`.

CI (`.github/workflows/test.yml`, job `verifyDocsSite`) runs the same script.

!!! note "Maintenance"
    Material for MkDocs announces end of life on 5 May 2027 (critical fixes
    until then) and names Zensical, which reads the same `mkdocs.yml`, as its
    successor. Plan the switch before that date; until then bump the pins in
    `requirements.txt` deliberately and keep the strict build green.

## Writing rules

- English only; describe what the code and configuration do, and link the
  source document instead of copying long tables.
- Keep diagrams narrow: top-to-bottom layouts, a few words per label, at most
  four participants in a sequence diagram; put endpoints and field names in
  the text or a table below. A diagram wider than the page is scaled down
  until its text is unreadable. Every diagram can also be clicked to open at
  full size (`docs/assets/javascripts/diagram-zoom.js`).
- Draw trees, not webs: if two branches can both end in the same two states,
  repeat the result boxes instead of crossing lines (see the payment outcomes),
  and leave secondary connections to a sentence below the diagram.
- Every decision shows all of its branches; never hide a box to bend an arrow.
- The hook `docs-site/hooks/mermaid_checks.py` fails the strict build early on
  five things that render badly: `;` inside a sequence diagram (it ends the
  statement, so the page shows raw source), a self-message such as `B->>B:`
  (its label is drawn over the lifeline; use `Note over B:`), a box hidden with
  `fill:none`/`stroke:none`, per-node `style` colours (the theme forces its own
  label colour, so dark fills end up with dark text), and an unquoted
  dotted-edge label with a `.` in it (`A -. v3.21.0 .-> B` ends the label at
  the first dot; write `A -.->|v3.21.0| B`). The rendered-page test catches
  anything else.
- New pages must be added to `nav` in `docs-site/mkdocs.yml`.
- Reference documents live in `docs-site/docs/reference/`; add new ones to the
  `Reference` section of `nav` and to the table in `reference/index.md`.
