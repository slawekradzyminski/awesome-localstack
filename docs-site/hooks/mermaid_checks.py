"""MkDocs hook: fail the strict build on Mermaid diagrams that render badly."""

from __future__ import annotations

import logging
import re

log = logging.getLogger("mkdocs.hooks.mermaid_checks")
SELF_MESSAGE = re.compile(r"\s*(\w+)\s*-{1,2}[>x)]{1,2}[+-]?\s*(\w+)\s*:")
# A dotted edge with an inline label: A -. label .-> B
DOTTED_LABEL = re.compile(r"-\.\s+(?P<label>[^\"|]*?)\s+\.-")
MERMAID_BLOCK = re.compile(r"^```mermaid\n(?P<body>.*?)^```", re.MULTILINE | re.DOTALL)


def _check_mermaid(markdown: str, src_uri: str) -> None:
    """Warn (and so fail the strict build) on Mermaid that renders badly.

    - In sequence diagrams `;` ends a statement, so a message or note containing
      one is a parse error and Material shows the raw source instead.
    - A self-message (A->>A) draws its label across the lifeline and under step
      numbers; a note reads better.
    - A node hidden with fill/stroke none looks like a broken arrow.
    - Per-node `style` colours clash with the theme's forced label colour.
    - An unquoted dotted-edge label containing `.` (A -. v3.21.0 .-> B) ends
      the label early, so the whole diagram fails to parse.

    docs-site/tests/verify_rendered_docs.py parses every diagram with the real
    Mermaid; these rules only catch the common mistakes early.
    """
    for block in MERMAID_BLOCK.finditer(markdown):
        body = block.group("body")
        if re.search(r"^\s*style\s+\S+\s", body, re.MULTILINE):
            log.warning("%s: Mermaid diagram sets per-node `style` colours; the theme forces its own "
                        "label colour (dark text on dark fills), so leave the colours to the theme", src_uri)
        if re.search(r"fill:\s*none|stroke:\s*none", body):
            log.warning("%s: Mermaid diagram hides a node (fill/stroke none); show every step", src_uri)
        for label in DOTTED_LABEL.finditer(body):
            if "." in label.group("label"):
                log.warning("%s: Mermaid dotted-edge label contains '.', which ends the label; "
                            "use A -.->|label| B or quote it: %s", src_uri, label.group(0))
        if not body.lstrip().startswith("sequenceDiagram"):
            continue
        for line in body.splitlines():
            if ";" in line and not line.strip().startswith("%%"):
                log.warning("%s: Mermaid sequence diagram line contains ';': %s", src_uri, line.strip())
            self_message = SELF_MESSAGE.match(line)
            if self_message and self_message.group(1) == self_message.group(2):
                log.warning("%s: Mermaid self-message draws its label over the lifeline; "
                            "use 'Note over %s: ...' instead: %s",
                            src_uri, self_message.group(1), line.strip())


def on_page_markdown(markdown, page, config, files):
    _check_mermaid(markdown, page.file.src_uri)
    return markdown
