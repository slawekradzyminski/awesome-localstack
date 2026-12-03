"""MkDocs hook: keep pages marked `robots: noindex` out of sitemap.xml.

Such pages are reachable only by their URL (they are listed under `not_in_nav` and excluded
from search in their front matter); the sitemap would otherwise still list them.
"""

from __future__ import annotations

import re
from pathlib import Path

_hidden: set[str] = set()


def on_pre_build(config):
    _hidden.clear()


def on_page_markdown(markdown, page, config, files):
    robots = str(page.meta.get("robots", ""))
    if "noindex" in robots.lower():
        _hidden.add(page.url)
    return markdown


def on_post_build(config):
    sitemap = Path(config.site_dir) / "sitemap.xml"
    if not _hidden or not sitemap.exists():
        return
    text = sitemap.read_text(encoding="utf-8")
    for url in _hidden:
        text = re.sub(
            r"\s*<url>\s*<loc>[^<]*/" + re.escape(url) + r"</loc>.*?</url>",
            "",
            text,
            flags=re.DOTALL,
        )
    sitemap.write_text(text, encoding="utf-8")
    gz = sitemap.with_suffix(".xml.gz")
    if gz.exists():
        import gzip

        gz.write_bytes(gzip.compress(text.encode("utf-8")))
