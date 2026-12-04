#!/usr/bin/env python3
"""Open every page of a running docs wiki in Chromium and fail on broken output.

`mkdocs build --strict` checks links, anchors and the Mermaid rules in
hooks/mermaid_checks.py, but not whether a page *renders*: a Mermaid diagram
with a syntax error is shown as raw source, and Markdown that Python-Markdown
did not understand is shown as literal text. This script checks the result a
reader sees, page by page (the list comes from the site's sitemap.xml):

- every Mermaid diagram parses with the site's own pinned mermaid.min.js and
  is rendered (no `pre.mermaid` source block is left on the page);
- the article text has no leftover Markdown syntax (`**bold**`, `[text](url)`,
  table rows, headings, admonitions, code fences);
- the page logs no JavaScript errors.

Usage:
    python3 docs-site/tests/verify_rendered_docs.py [BASE_URL]

BASE_URL defaults to http://127.0.0.1:8090/docs/ (the CI smoke-test
container). Needs `pip install -r docs-site/tests/requirements.txt` and
`playwright install chromium`.
"""

from __future__ import annotations

import html
import re
import sys
import urllib.request
from urllib.parse import urljoin, urlparse
from xml.etree import ElementTree

from playwright.sync_api import Error as PlaywrightError
from playwright.sync_api import sync_playwright

MERMAID_SOURCE = re.compile(r'<pre class="mermaid"><code>(?P<body>.*?)</code></pre>', re.DOTALL)
SITEMAP_NS = {"s": "http://www.sitemaps.org/schemas/sitemap/0.9"}

# Visible text of the article (code, diagrams and the copy buttons removed),
# one entry per block element so line-based patterns stay meaningful.
ARTICLE_TEXT = """() => {
  const article = document.querySelector('article');
  if (!article) return null;
  const copy = article.cloneNode(true);
  copy.querySelectorAll('pre, code, .mermaid, script, style, .headerlink').forEach(e => e.remove());
  return [...copy.querySelectorAll('p, li, td, th, h1, h2, h3, h4, h5, h6, dt, dd, summary, .admonition-title')]
    .map(e => e.innerText.trim()).filter(Boolean);
}"""

# The parser of the site's own mermaid.min.js; returns the error message or null.
PARSE_MERMAID = """async source => {
  if (typeof mermaid === 'undefined') return 'mermaid.min.js is not loaded';
  try { await mermaid.parse(source); return null; }
  catch (error) { return String(error && error.message || error); }
}"""

LEFTOVER_MARKDOWN = [
    (re.compile(r"\*\*\S"), "bold marker `**`"),
    (re.compile(r"\]\([^)\s]+\)"), "link syntax `[text](url)`"),
    (re.compile(r"^\|.*\|"), "table row `| ... |`"),
    (re.compile(r"^\s*\|?\s*:?-{3,}:?\s*\|"), "table separator `|---|`"),
    (re.compile(r"^#{1,6} "), "heading `#`"),
    (re.compile(r"^(!!!|\?\?\?\+?) "), "admonition `!!!`"),
    (re.compile(r"```|~~~"), "code fence"),
    (re.compile(r"\{:\s"), "attribute list `{: ...}`"),
]


def page_urls(base: str) -> list[str]:
    with urllib.request.urlopen(urljoin(base, "sitemap.xml"), timeout=30) as response:
        tree = ElementTree.fromstring(response.read())
    urls = []
    for loc in tree.findall("s:url/s:loc", SITEMAP_NS):
        # The sitemap carries the production site_url; check the same path here.
        path = urlparse(loc.text.strip()).path
        base_path = urlparse(base).path
        relative = path[len(base_path):] if path.startswith(base_path) else path.lstrip("/")
        urls.append(urljoin(base, relative))
    if not urls:
        raise SystemExit(f"no pages in {urljoin(base, 'sitemap.xml')}")
    return urls


def mermaid_sources(url: str) -> list[str]:
    with urllib.request.urlopen(url, timeout=30) as response:
        page = response.read().decode()
    return [html.unescape(m.group("body")) for m in MERMAID_SOURCE.finditer(page)]


def check_page(page, url: str) -> list[str]:
    problems: list[str] = []
    errors: list[str] = []
    page.on("pageerror", lambda exc: errors.append(str(exc)))
    page.on("console", lambda msg: errors.append(msg.text) if msg.type == "error" else None)

    sources = mermaid_sources(url)
    page.goto(url, wait_until="load")

    if sources:
        for index, source in enumerate(sources, 1):
            error = page.evaluate(PARSE_MERMAID, source)
            if error:
                detail = " ".join(line.strip() for line in error.split("\n")[:3] if line.strip())
                problems.append(f"Mermaid diagram {index} does not parse: {detail}")
        try:
            page.wait_for_function("() => !document.querySelector('pre.mermaid')", timeout=15000)
        except PlaywrightError:
            left = page.locator("pre.mermaid").count()
            problems.append(f"{left} Mermaid diagram(s) left unrendered (shown as source)")

    blocks = page.evaluate(ARTICLE_TEXT)
    if blocks is None:
        problems.append("no <article> element")
    else:
        for block in blocks:
            for line in block.splitlines():
                for pattern, name in LEFTOVER_MARKDOWN:
                    if pattern.search(line):
                        problems.append(f"leftover Markdown ({name}): {line.strip()[:120]}")

    problems.extend(f"JavaScript error: {error[:200]}" for error in errors)
    return problems


def main() -> int:
    base = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:8090/docs/"
    if not base.endswith("/"):
        base += "/"
    urls = page_urls(base)
    failures = 0
    with sync_playwright() as playwright:
        browser = playwright.chromium.launch()
        for url in urls:
            page = browser.new_page()
            try:
                problems = check_page(page, url)
            finally:
                page.close()
            for problem in problems:
                print(f"FAIL {url}: {problem}")
            failures += bool(problems)
        browser.close()
    print(f"{len(urls)} pages checked, {failures} with problems")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
