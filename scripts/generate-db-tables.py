#!/usr/bin/env python3
"""Write the testers' table reference (docs-site/docs/testers/database-tables.md).

Reads every table of the application schemas from a running stack's PostgreSQL
(`docker compose exec postgres psql`) and writes one section per schema: each
table with its columns, types, nullability, defaults, keys, references and
CHECK constraints. The output depends only on the schema, not on data or image
tags, so a diff means a migration changed the schema.

    python3 scripts/generate-db-tables.py            # rewrite the page
    python3 scripts/generate-db-tables.py --check    # exit 1 and print a diff when stale

The stack must be up with every service migrated. Compose files and project come
from the usual environment (COMPOSE_FILE, COMPOSE_PROJECT_NAME); the default is
lightweight-docker-compose.yml. CI runs --check on the lightweight stack and only
warns, so a release that changes a schema is not blocked: regenerate the page in
a follow-up.
"""

from __future__ import annotations

import argparse
import difflib
import json
import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "docs-site/docs/testers/database-tables.md"

SCHEMAS = (
    ("public", "backend", "Users, catalog, carts, orders, coupons, gift cards, loyalty, the event feed, the traffic monitor"),
    ("warehouse", "warehouse-service", "Stock ledger and reservations, shipments, tracking, returns, suppliers, purchase orders"),
    ("payment", "payment-service", "Card payments, refunds, idempotency keys"),
    ("notification", "notification-service", "Commerce emails and user webhooks"),
    ("delivery", "delivery-service", "Courier deliveries and their events"),
)
# Migration bookkeeping: listed once, not described.
HISTORY_TABLES = {"flyway_schema_history", "_sqlx_migrations"}

QUERY = r"""
SELECT coalesce(json_agg(t ORDER BY t.schema, t.name), '[]'::json)
FROM (
  SELECT n.nspname AS schema,
         c.relname AS name,
         obj_description(c.oid, 'pg_class') AS comment,
         (SELECT json_agg(json_build_object(
                    'name', a.attname,
                    'type', format_type(a.atttypid, a.atttypmod),
                    'not_null', a.attnotnull,
                    'identity', a.attidentity <> '',
                    'default', pg_get_expr(d.adbin, d.adrelid))
                  ORDER BY a.attnum)
            FROM pg_attribute a
            LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
           WHERE a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped) AS columns,
         (SELECT json_agg(json_build_object(
                    'type', con.contype,
                    'name', con.conname,
                    'columns', (SELECT json_agg(a.attname ORDER BY k.ord)
                                  FROM unnest(con.conkey) WITH ORDINALITY k(attnum, ord)
                                  JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = k.attnum),
                    'ref_table', CASE WHEN con.contype = 'f'
                                      THEN rn.nspname || '.' || rc.relname END,
                    'ref_columns', (SELECT json_agg(a.attname ORDER BY k.ord)
                                      FROM unnest(con.confkey) WITH ORDINALITY k(attnum, ord)
                                      JOIN pg_attribute a ON a.attrelid = con.confrelid AND a.attnum = k.attnum),
                    'definition', CASE WHEN con.contype = 'c' THEN pg_get_constraintdef(con.oid) END)
                  ORDER BY con.contype, con.conname)
            FROM pg_constraint con
            LEFT JOIN pg_class rc ON rc.oid = con.confrelid
            LEFT JOIN pg_namespace rn ON rn.oid = rc.relnamespace
           WHERE con.conrelid = c.oid AND con.contype IN ('p', 'u', 'f', 'c')) AS constraints
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE c.relkind IN ('r', 'p')
     AND n.nspname IN ('public', 'warehouse', 'payment', 'notification', 'delivery')
) t
"""


def read_tables() -> list[dict]:
    compose = ["docker", "compose"]
    if "COMPOSE_FILE" not in os.environ:
        compose += ["-f", "lightweight-docker-compose.yml"]
    result = subprocess.run(
        [*compose, "exec", "-T", "postgres", "psql", "-U", "postgres", "-d", "testdb",
         "-v", "ON_ERROR_STOP=1", "-At", "-c", QUERY],
        cwd=ROOT, check=True, capture_output=True, text=True,
    )
    return json.loads(result.stdout)


def cell(text: str) -> str:
    return text.replace("|", "\\|").replace("\n", " ")


def short_default(column: dict) -> str:
    if column["identity"]:
        return "identity"
    value = column["default"] or ""
    if value.startswith("nextval("):
        return "sequence"
    return f"`{cell(value)}`" if value else ""


def render_table(table: dict) -> list[str]:
    constraints = table["constraints"] or []
    primary = next((c["columns"] for c in constraints if c["type"] == "p"), [])
    unique = [c["columns"] for c in constraints if c["type"] == "u"]
    foreign = {}
    for con in constraints:
        if con["type"] == "f" and len(con["columns"]) == 1:
            foreign[con["columns"][0]] = f"{con['ref_table']}.{con['ref_columns'][0]}"
    lines = [f"### {table['schema']}.{table['name']}", ""]
    if table["comment"]:
        lines += [table["comment"], ""]
    lines += ["| Column | Type | Null | Default | Key | References |",
              "| --- | --- | --- | --- | --- | --- |"]
    for column in table["columns"]:
        name = column["name"]
        keys = []
        if name in primary:
            keys.append("PK")
        if any(cols == [name] for cols in unique):
            keys.append("unique")
        lines.append(
            f"| `{name}` | {cell(column['type'])} | {'' if column['not_null'] else 'yes'} "
            f"| {short_default(column)} | {', '.join(keys)} | "
            f"{'`' + foreign[name] + '`' if name in foreign else ''} |"
        )
    extras = []
    if len(primary) > 1:
        extras.append(f"- primary key ({', '.join(f'`{c}`' for c in primary)})")
    for cols in unique:
        if len(cols) > 1:
            extras.append(f"- unique ({', '.join(f'`{c}`' for c in cols)})")
    for con in constraints:
        if con["type"] == "f" and len(con["columns"]) > 1:
            extras.append(
                f"- ({', '.join(con['columns'])}) references `{con['ref_table']}` "
                f"({', '.join(con['ref_columns'])})"
            )
        if con["type"] == "c":
            extras.append(f"- check `{cell(con['definition'])}`")
    if extras:
        lines += ["", *extras]
    return lines + [""]


def render(tables: list[dict]) -> str:
    lines = [
        "# Table reference",
        "",
        "<!-- Generated by scripts/generate-db-tables.py from the lightweight profile. Do not edit. -->",
        "",
        "Every table of the application schemas, generated from a running stack. For",
        "how to connect, diagrams of the main tables and sample queries, see",
        "[Database for testers](database.md).",
        "",
        "**Null** says `yes` when a column may be empty. **Default** shows what the",
        "database fills in when an insert leaves the column out (`identity` and",
        "`sequence` are generated ids). The `check` lines list the rules the database",
        "itself enforces, such as the allowed status values: data that breaks them can",
        "never be stored, whatever the API does.",
        "",
    ]
    for schema, owner, purpose in SCHEMAS:
        in_schema = [t for t in tables if t["schema"] == schema]
        history = sorted(t["name"] for t in in_schema if t["name"] in HISTORY_TABLES)
        described = [t for t in in_schema if t["name"] not in HISTORY_TABLES]
        lines += [f"## {schema}", "", f"Owned by **{owner}**: {purpose}.", ""]
        # Heading anchors follow the default toc slug: `### public.orders` -> #publicorders.
        lines += [", ".join(f"[`{t['name']}`](#{schema}{t['name']})" for t in described), ""]
        if history:
            lines += [f"Migration history: {', '.join(f'`{name}`' for name in history)}.", ""]
        for table in described:
            lines += render_table(table)
    return "\n".join(lines).rstrip() + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--check", action="store_true", help="fail with a diff when the page is stale")
    args = parser.parse_args()
    page = render(read_tables())
    if args.check:
        current = OUTPUT.read_text() if OUTPUT.exists() else ""
        if current == page:
            print(f"{OUTPUT.relative_to(ROOT)} matches the database schema")
            return 0
        sys.stdout.writelines(difflib.unified_diff(
            current.splitlines(keepends=True), page.splitlines(keepends=True),
            fromfile=str(OUTPUT.relative_to(ROOT)), tofile="database"))
        print(f"\n{OUTPUT.relative_to(ROOT)} is stale: run scripts/generate-db-tables.py", file=sys.stderr)
        return 1
    OUTPUT.write_text(page)
    print(f"wrote {OUTPUT.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
