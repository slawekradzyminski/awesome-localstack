#!/usr/bin/env bash
# Build the docs wiki image (mkdocs build --strict), run it, smoke-test the
# nginx routes and open every page in Chromium (docs-site/tests/
# verify_rendered_docs.py: Mermaid diagrams parse and render, no leftover
# Markdown syntax, no JavaScript errors). CI's verifyDocsSite job runs this;
# locally: `make docs-verify`.
#
# DOCS_TEST_VENV (default .cache/docs-tests) holds Playwright; DOCS_TEST_PORT
# (default 8090) is the published port of the test container.
set -Eeuo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENV="${DOCS_TEST_VENV:-$ROOT/.cache/docs-tests}"
PORT="${DOCS_TEST_PORT:-8090}"
BASE="http://127.0.0.1:$PORT"
NAME="docs-verify-$$"

docker build -t awesome-localstack/docs:local "$ROOT/docs-site"
docker run -d --name "$NAME" --memory 32m -p "127.0.0.1:$PORT:80" awesome-localstack/docs:local >/dev/null
trap 'status=$?; [[ $status -eq 0 ]] || docker logs "$NAME" || true; docker rm -f "$NAME" >/dev/null' EXIT
for _ in $(seq 1 30); do
  curl --fail --silent --output /dev/null "$BASE/docs/" && break
  sleep 1
done

curl --fail --silent --show-error "$BASE/docs/" | grep -F 'Awesome LocalStack Wiki' >/dev/null
curl --fail --silent --show-error --output /dev/null "$BASE/docs/flows/payments/"
curl --fail --silent --show-error --output /dev/null "$BASE/docs/reference/ANSIBLE/"
curl --fail --silent --show-error --output /dev/null "$BASE/docs/assets/javascripts/mermaid.min.js"
test "$(curl --silent --output /dev/null --write-out '%{http_code}' "$BASE/docs/no-such-page/")" = 404
test "$(curl --silent --output /dev/null --write-out '%{http_code} %header{location}' "$BASE/docs")" = "301 /docs/"
# The production wiki has no trainer pages (bug mode answer key).
test "$(curl --silent --output /dev/null --write-out '%{http_code}' "$BASE/docs/t-33f1f1f5/")" = 404
echo "docs routes: OK"

if [[ ! -x "$VENV/bin/python" ]]; then
  python3 -m venv "$VENV"
fi
"$VENV/bin/pip" install --quiet --disable-pip-version-check -r "$ROOT/docs-site/tests/requirements.txt"
if [[ "${CI:-}" == true ]]; then
  "$VENV/bin/python" -m playwright install --with-deps chromium
else
  "$VENV/bin/python" -m playwright install chromium
fi
"$VENV/bin/python" "$ROOT/docs-site/tests/verify_rendered_docs.py" "$BASE/docs/"
