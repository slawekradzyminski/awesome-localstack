"""Unit tests for scripts/release-train.py (no network, no Docker: side effects go through fake shells).

Run: python3 -m unittest discover -s scripts -p test_release_train.py
"""

import contextlib
import datetime as dt
import io
import importlib.util
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

SPEC = importlib.util.spec_from_file_location("release_train", Path(__file__).with_name("release-train.py"))
rt = importlib.util.module_from_spec(SPEC)
sys.modules["release_train"] = rt  # dataclasses resolve annotations through sys.modules
SPEC.loader.exec_module(rt)

OLD_DIGEST = "sha256:" + "a" * 64
NEW_DIGEST = "sha256:" + "b" * 64
HIST_DIGEST = "sha256:" + "c" * 64


class VersionParsing(unittest.TestCase):
    def test_semver_with_and_without_prefix(self):
        self.assertEqual(rt.parse_version("3.17.0"), (3, 17, 0))
        self.assertEqual(rt.parse_version("v1.4.10"), (1, 4, 10))

    def test_non_release_versions(self):
        for text in ("3.17.0-SNAPSHOT", "1.0.0-rc1", "latest", "3.17"):
            self.assertIsNone(rt.parse_version(text), text)

    def test_pom_project_version_not_parent(self):
        pom = """<project xmlns="http://maven.apache.org/POM/4.0.0">
          <parent><groupId>org.springframework.boot</groupId><version>4.0.1</version></parent>
          <artifactId>svc</artifactId><version>1.4.0</version>
          <dependencies><dependency><version>9.9.9</version></dependency></dependencies>
        </project>"""
        self.assertEqual(rt.pom_version(pom), "1.4.0")

    def test_cargo_version_reads_the_package_version(self):
        toml = '[package]\nname = "svc"\nversion = "1.0.0"\nedition = "2024"\n\n[dependencies]\nserde = "1"\n'
        self.assertEqual(rt.cargo_version(toml), "1.0.0")
        with self.assertRaises(ValueError):
            rt.cargo_version('[package]\nname = "svc"\n')

    def test_pom_without_namespace_and_inherited_version(self):
        self.assertEqual(rt.pom_version("<project><version>2.0.0</version></project>"), "2.0.0")
        with self.assertRaises(ValueError):
            rt.pom_version("<project><parent><version>1</version></parent></project>")

    def test_package_json(self):
        self.assertEqual(rt.package_version('{"name": "f", "version": "3.13.0"}'), "3.13.0")
        with self.assertRaises(ValueError):
            rt.package_version('{"name": "f"}')

    def test_latest_tag_is_semantic_not_lexical(self):
        self.assertEqual(rt.latest_tag(["v3.9.0", "v3.10.0", "v3.10.0-rc1", "nightly"]), "v3.10.0")
        self.assertIsNone(rt.latest_tag(["nightly"]))

    def test_plan_action(self):
        self.assertEqual(rt.plan_action("3.17.0", ["v3.16.0"], "3.16.0"), "tag, publish, pin")
        self.assertEqual(rt.plan_action("3.17.0", ["v3.17.0"], "3.16.0"), "pin")
        self.assertEqual(rt.plan_action("3.17.0", ["v3.17.0"], "3.17.0"), "up to date")
        self.assertTrue(rt.plan_action("3.17.0-SNAPSHOT", [], "3.16.0").startswith("skip"))
        self.assertTrue(rt.plan_action("3.16.0", ["v3.17.0"], "3.16.0").startswith("skip"))


class PinReplacement(unittest.TestCase):
    COMPOSE = (
        "services:\n"
        f"  backend:\n    image: slawekradzyminski/backend:3.16.0@{OLD_DIGEST}\n"
        f"  aitesters-backend:\n    image: slawekradzyminski/backend:3.16.0@{OLD_DIGEST}\n"
        f"  compat:\n    image: ${{COMPAT_BACKEND_IMAGE:-slawekradzyminski/backend:3.16.0@{OLD_DIGEST}}}\n"
        f"  warehouse-service:\n    image: slawekradzyminski/warehouse-service:1.3.0@{OLD_DIGEST}\n"
    )

    def test_current_pin(self):
        self.assertEqual(rt.current_pin(self.COMPOSE, "backend"), ("3.16.0", OLD_DIGEST))
        self.assertIsNone(rt.current_pin(self.COMPOSE, "frontend"))

    def test_conflicting_pins_are_an_error(self):
        text = self.COMPOSE + f"    image: slawekradzyminski/backend:3.15.0@{HIST_DIGEST}\n"
        with self.assertRaises(ValueError):
            rt.current_pin(text, "backend")

    def test_replace_every_current_reference_including_env_default(self):
        text, count = rt.replace_pin(self.COMPOSE, "backend", ("3.16.0", OLD_DIGEST), ("3.17.0", NEW_DIGEST))
        self.assertEqual(count, 3)
        self.assertNotIn("backend:3.16.0", text)
        self.assertIn(f"${{COMPAT_BACKEND_IMAGE:-slawekradzyminski/backend:3.17.0@{NEW_DIGEST}}}", text)
        self.assertIn(f"warehouse-service:1.3.0@{OLD_DIGEST}", text)

    def test_other_images_with_the_same_prefix_are_untouched(self):
        text = f"image: slawekradzyminski/backend-extra:3.16.0@{OLD_DIGEST}\n"
        self.assertEqual(rt.replace_pin(text, "backend", ("3.16.0", OLD_DIGEST), ("3.17.0", NEW_DIGEST))[1], 0)

    DOC = (
        "# Releases\n\n"
        "## Event feed: backend 3.16.0 — 11 November 2026\n\n"
        f"| `slawekradzyminski/backend:3.16.0@{OLD_DIGEST}` | PR | run |\n\n"
        "## Older — 1 November 2026\n\n"
        f"| `slawekradzyminski/backend:3.15.0@{HIST_DIGEST}` | PR | run |\n\n"
        "## Current compatibility set\n\n"
        "Commerce wave 3, released 11 November 2026:\n\n"
        "| Service | Immutable image |\n| --- | --- |\n"
        f"| Backend | `slawekradzyminski/backend:3.16.0@{OLD_DIGEST}` |\n\n"
        "## Release sequence\n\n"
        f"Rollback: `slawekradzyminski/backend:3.16.0@{OLD_DIGEST}`\n"
    )

    def test_compat_set_only_changes_current_section(self):
        doc = rt.update_compat_set(self.DOC, "backend", ("3.16.0", OLD_DIGEST), ("3.17.0", NEW_DIGEST),
                                   "Release train: backend 3.17.0, released 12 November 2026")
        start, end = rt.section_bounds(doc, rt.COMPAT_HEADING)
        self.assertIn(f"backend:3.17.0@{NEW_DIGEST}", doc[start:end])
        self.assertIn("Release train: backend 3.17.0, released 12 November 2026:\n", doc[start:end])
        # History rows (same digest in an older section, and after the section) stay.
        self.assertEqual(doc[:start], self.DOC[:start])
        self.assertTrue(doc.endswith(f"Rollback: `slawekradzyminski/backend:3.16.0@{OLD_DIGEST}`\n"))

    def test_compat_set_must_list_the_old_reference(self):
        with self.assertRaises(ValueError):
            rt.update_compat_set(self.DOC, "backend", ("3.15.0", HIST_DIGEST), ("3.17.0", NEW_DIGEST))


class PendingFirstRelease(unittest.TestCase):
    """notification-service before its first release: placeholder on the server, bare tag locally."""

    SERVER = ("  notification-service:\n"
              "    image: slawekradzyminski/notification-service:1.0.0@sha256:PENDING_NOTIFICATION_SERVICE_DIGEST\n"
              "  aitesters-notification-service:\n"
              "    image: slawekradzyminski/notification-service:1.0.0@sha256:PENDING_NOTIFICATION_SERVICE_DIGEST\n"
              f"  payment-service:\n    image: slawekradzyminski/payment-service:1.2.1@{OLD_DIGEST}\n")
    LOCAL = "  notification-service:\n    image: slawekradzyminski/notification-service:1.0.0\n"

    def test_pending_pin_reads_the_placeholder_only(self):
        self.assertEqual(rt.pending_pin(self.SERVER, "notification-service"), "1.0.0")
        self.assertIsNone(rt.current_pin(self.SERVER, "notification-service"))
        self.assertIsNone(rt.pending_pin(self.LOCAL, "notification-service"))
        self.assertIsNone(rt.pending_pin(self.SERVER, "payment-service"))

    def test_replace_pending_pins_placeholders_and_bare_tags(self):
        text, count = rt.replace_pending(self.SERVER, "notification-service", ("1.0.0", NEW_DIGEST))
        self.assertEqual(count, 2)
        self.assertNotIn("PENDING", text)
        self.assertEqual(rt.current_pin(text, "notification-service"), ("1.0.0", NEW_DIGEST))
        self.assertIn(f"payment-service:1.2.1@{OLD_DIGEST}", text)
        local, count = rt.replace_pending(self.LOCAL, "notification-service", ("1.0.1", NEW_DIGEST))
        self.assertEqual((count, rt.current_pin(local, "notification-service")), (1, ("1.0.1", NEW_DIGEST)))

    def test_replace_pending_never_touches_a_real_pin(self):
        text = f"image: slawekradzyminski/notification-service:1.0.0@{OLD_DIGEST}\n"
        self.assertEqual(rt.replace_pending(text, "notification-service", ("1.0.1", NEW_DIGEST))[1], 0)

    def test_plan_pins_a_pending_image(self):
        repo = next(r for r in rt.REPOS if r.key == "notification-service")
        state = rt.RepoState(repo, "master", "0" * 40, "1.0.0", [], None, "1.0.0")
        self.assertEqual(state.action, "tag, publish, pin")
        self.assertTrue(state.releasing)

    def test_compat_set_replaces_the_pending_row(self):
        doc = ("# R\n\n## Current compatibility set\n\nWave, released 1 November 2026:\n\n"
               "| Notification service | `slawekradzyminski/notification-service:1.0.0@sha256:"
               "PENDING_NOTIFICATION_SERVICE_DIGEST` |\n\n## Release sequence\n\n"
               "`slawekradzyminski/notification-service:1.0.0` history\n")
        updated = rt.update_compat_set(doc, "notification-service", ("1.0.0", None), ("1.0.0", NEW_DIGEST),
                                       "Release train: notification-service 1.0.0, released 20 November 2026")
        self.assertIn(f"| `slawekradzyminski/notification-service:1.0.0@{NEW_DIGEST}` |", updated)
        self.assertIn("Release train: notification-service 1.0.0, released 20 November 2026:\n", updated)
        self.assertTrue(updated.endswith("`slawekradzyminski/notification-service:1.0.0` history\n"))
        with self.assertRaises(ValueError):
            rt.update_compat_set(updated, "notification-service", ("1.0.0", None), ("1.0.1", NEW_DIGEST))


class ReleaseSection(unittest.TestCase):
    def released(self):
        backend = rt.REPOS[0]
        return [rt.Released(backend, "3.17.0", NEW_DIGEST, "0123456789abcdef",
                            "https://github.com/slawekradzyminski/test-secure-backend/pull/95",
                            "https://github.com/slawekradzyminski/test-secure-backend/actions/runs/1")]

    def test_render(self):
        section = rt.render_release_section(self.released(), {"frontend": "3.12.0"}, dt.date(2026, 11, 12))
        self.assertTrue(section.startswith("## Release train: backend 3.17.0 — 12 November 2026\n"))
        self.assertIn(f"| `slawekradzyminski/backend-rs:3.17.0@{NEW_DIGEST}` | "
                      "[PR #95](https://github.com/slawekradzyminski/test-secure-backend/pull/95), `0123456` | "
                      "[run](https://github.com/slawekradzyminski/test-secure-backend/actions/runs/1) |", section)
        self.assertIn("| `slawekradzyminski/frontend:3.12.0` | unchanged | unchanged |", section)
        self.assertTrue(section.endswith("\n\n"))

    def test_render_without_links(self):
        item = rt.Released(rt.REPOS[1], "1.4.0", NEW_DIGEST)
        section = rt.render_release_section([item], {}, dt.date(2026, 11, 12))
        self.assertIn(f"| `slawekradzyminski/warehouse-service-rs:1.4.0@{NEW_DIGEST}` | — | — |", section)

    def test_insert_above_newest_dated_section(self):
        doc = PinReplacement.DOC
        section = rt.render_release_section(self.released(), {}, dt.date(2026, 11, 12))
        updated = rt.insert_release_section(doc, section)
        self.assertLess(updated.index("## Release train"), updated.index("## Event feed"))
        self.assertGreater(updated.index("## Release train"), updated.index("# Releases"))

    def test_render_matches_the_dated_heading_pattern(self):
        section = rt.render_release_section(self.released(), {}, dt.date(2026, 11, 2))
        once = rt.insert_release_section("# R\n\n## Current compatibility set\n", section)
        self.assertIn("— 2 November 2026", once)
        # The new section is itself recognized as the newest dated section next time.
        twice = rt.insert_release_section(once, "## Next — 3 November 2026\n\n")
        self.assertLess(twice.index("## Next"), twice.index("## Release train"))

    def test_insert_uses_dates_not_document_order(self):
        doc = ("# R\n\n## Maintenance — 22 October 2026\n\nx\n\n"
               "## Event feed — 11 November 2026\n\ny\n\n## Older — 8 November 2026\n")
        updated = rt.insert_release_section(doc, "## New — 12 November 2026\n\n")
        self.assertLess(updated.index("## Maintenance"), updated.index("## New"))
        self.assertLess(updated.index("## New"), updated.index("## Event feed"))


class DeployTarget(unittest.TestCase):
    def test_backend_version_change_needs_the_coordinated_upgrade(self):
        self.assertEqual(rt.choose_deploy_target("3.16.0", "3.17.0"), "ansible-deploy-backend-upgrade")

    def test_unchanged_backend_uses_the_normal_deploy(self):
        self.assertEqual(rt.choose_deploy_target("3.16.0", "3.16.0"), "ansible-deploy")

    def test_unknown_previous_backend_is_treated_as_a_change(self):
        self.assertEqual(rt.choose_deploy_target(None, "3.17.0"), "ansible-deploy-backend-upgrade")
        with self.assertRaises(ValueError):
            rt.choose_deploy_target("3.16.0", None)

    def test_clock_drift(self):
        self.assertEqual(rt.clock_drift(100.0, 93.0), 7.0)
        self.assertEqual(rt.clock_drift(93.0, 100.0), 7.0)


class Parser(unittest.TestCase):
    def test_global_dry_run_and_subcommands(self):
        args = rt.build_parser().parse_args(["--dry-run", "deploy"])
        self.assertTrue(args.dry_run)
        self.assertFalse(args.yes)
        self.assertEqual(rt.build_parser().parse_args(["verify", "--compat"]).compat, True)

    def test_consumer_is_optional(self):
        args = rt.build_parser().parse_args(["plan"])
        self.assertNotIn("consumer", [r.key for r in rt.selected_repos(args)])
        args = rt.build_parser().parse_args(["--with-consumer", "plan"])
        self.assertIn("consumer", [r.key for r in rt.selected_repos(args)])
        args = rt.build_parser().parse_args(["--only", "backend,consumer", "plan"])
        self.assertEqual([r.key for r in rt.selected_repos(args)], ["backend", "consumer"])


if __name__ == "__main__":
    unittest.main()


class CompatCommandTest(unittest.TestCase):
    def test_passes_the_course_repo_and_published_ref(self):
        command = rt.compat_command(Path("/tmp/out"), Path("/x/ai-testers-api"), "origin/master")
        self.assertEqual(command[:4], ["python3", "scripts/verify-course-compatibility.py", "--output", "/tmp/out"])
        self.assertIn("--course-repo", command)
        self.assertEqual(command[command.index("--ref") + 1], "origin/master")
        self.assertIn("--graphql-preview", command)



class ChangedReleaseFiles(unittest.TestCase):
    class FakeShell:
        def __init__(self, output: str):
            self.output = output
            self.calls: list[list[str]] = []

        def read(self, args, **_kwargs):
            self.calls.append(args)
            # Shell.read strips stdout, which removed the first status column of porcelain output.
            return self.output.strip()

    def test_keeps_the_first_file_name_whole(self):
        shell = self.FakeShell("docker-compose.compatibility.yml\ndocs/CONTAINER_RELEASES.md\n")
        self.assertEqual(rt.changed_release_files(shell), ["docker-compose.compatibility.yml", "docs/CONTAINER_RELEASES.md"])
        self.assertEqual(shell.calls[0][:4], ["git", "diff", "--name-only", "HEAD"])

    def test_no_changes_is_empty(self):
        self.assertEqual(rt.changed_release_files(self.FakeShell("")), [])


class MergeAndReturnToMain(unittest.TestCase):
    """`pr --merge` from a release worktree while main is checked out elsewhere (27 November 2026):
    `gh pr merge --delete-branch` merged, then failed to switch the local checkout and exited 1."""

    ROOT = Path("/work/release")

    class FakeShell:
        def __init__(self, worktrees: str):
            self.worktrees = worktrees
            self.acts: list[list[str]] = []

        def act(self, args, **_kwargs):
            self.acts.append(args)
            return ""

        def read(self, args, **_kwargs):
            assert args == ["git", "worktree", "list", "--porcelain"], args
            return self.worktrees

    @staticmethod
    def porcelain(*entries: tuple[str, str | None]) -> str:
        blocks = []
        for path, branch in entries:
            blocks.append(f"worktree {path}\nHEAD {'0' * 40}\n"
                          + (f"branch refs/heads/{branch}" if branch else "detached"))
        return "\n\n".join(blocks)

    def merge(self, worktrees: str) -> list[list[str]]:
        shell = self.FakeShell(worktrees)
        with mock.patch.object(rt, "ROOT", self.ROOT):
            rt.merge_and_return_to_main(shell, "https://github.com/o/r/pull/9", "release/backend-3.25.2")
        return shell.acts

    def test_merges_on_github_only_and_detaches_when_main_is_in_another_worktree(self):
        acts = self.merge(self.porcelain(("/work/main", "main"), (str(self.ROOT), "release/backend-3.25.2")))

        self.assertEqual(acts, [
            ["gh", "pr", "merge", "https://github.com/o/r/pull/9", "--squash"],
            ["git", "push", "origin", "--delete", "release/backend-3.25.2"],
            ["git", "fetch", "origin", "main"],
            ["git", "switch", "--detach", "origin/main"],
            ["git", "branch", "-D", "release/backend-3.25.2"],
        ])

    def test_fast_forwards_main_when_no_other_worktree_holds_it(self):
        acts = self.merge(self.porcelain((str(self.ROOT), "release/backend-3.25.2"), ("/work/other", None)))

        self.assertIn(["git", "switch", "main"], acts)
        self.assertIn(["git", "merge", "--ff-only", "origin/main"], acts)
        self.assertNotIn(["git", "switch", "--detach", "origin/main"], acts)
        self.assertEqual(acts[-1], ["git", "branch", "-D", "release/backend-3.25.2"])

    def test_main_in_this_worktree_is_not_elsewhere(self):
        self.assertFalse(rt.main_checked_out_elsewhere(self.porcelain((str(self.ROOT), "main")), self.ROOT))
        self.assertFalse(rt.main_checked_out_elsewhere(self.porcelain(("/work/x", "main-old")), self.ROOT))
        self.assertTrue(rt.main_checked_out_elsewhere(self.porcelain(("/work/x", "main")), self.ROOT))


class DeployPreflight(unittest.TestCase):
    """The checks that would otherwise fail on the server, mid-deploy (deploy of 12 November 2026)."""

    class FakeShell:
        def __init__(self, failing: str | None = None):
            self.failing = failing
            self.events: list[tuple[str, list[str]]] = []

        def run(self, args, **_kwargs):
            self.events.append(("run", args))
            return 1 if self.failing and self.failing in args else 0

        def act(self, args, **_kwargs):
            self.events.append(("act", args))
            return ""

        def read(self, args, **_kwargs):
            if args[:2] == ["git", "show"]:
                return (rt.ROOT / rt.SERVER_COMPOSE).read_text()
            if "--abbrev-ref" in args:
                return "main"
            return "" if "--porcelain" in args else "same-sha"

    def test_validates_the_server_compose_file_and_builds_the_docs_image_strictly(self):
        compose, docs = rt.preflight_commands()
        self.assertEqual(compose, ["docker", "compose", "-f", "docker-compose.server.yml", "config", "--quiet"])
        self.assertEqual(docs[:2], ["docker", "build"])
        self.assertEqual(docs[docs.index("--build-context") + 1], "repo-docs=docs")
        self.assertEqual(docs[-1], "docs-site")
        self.assertIn("mkdocs build --strict", (rt.ROOT / "docs-site/Dockerfile").read_text())

    def test_docs_build_matches_the_server_build(self):
        compose = (rt.ROOT / rt.SERVER_COMPOSE).read_text()
        self.assertIn(f"context: ./{rt.DOCS_BUILD_CONTEXT}\n", compose)
        self.assertIn(f"repo-docs: ./{rt.DOCS_REPO_CONTEXT}\n", compose)

    def test_stops_at_the_first_failure(self):
        shell = self.FakeShell(failing="config")
        with self.assertRaises(SystemExit) as raised, contextlib.redirect_stdout(io.StringIO()):
            rt.run_preflight(shell)
        self.assertIn("Nothing was deployed", str(raised.exception))
        self.assertEqual(len(shell.events), 1)

    def deploy(self, shell):
        args = SimpleNamespace(yes=True, since="HEAD~1")
        with mock.patch.object(rt.os.path, "lexists", return_value=True), \
                contextlib.redirect_stdout(io.StringIO()):
            rt.cmd_deploy(shell, args)

    def test_backend_reference_falls_back_to_the_java_image(self):
        java = f"    image: slawekradzyminski/backend:3.25.2@{OLD_DIGEST}\n"
        rust = f"    image: slawekradzyminski/backend-rs:1.0.0@{NEW_DIGEST}\n"
        self.assertEqual(rt.backend_reference(java), "backend:3.25.2")
        self.assertEqual(rt.backend_reference(rust), "backend-rs:1.0.0")
        self.assertIsNone(rt.backend_reference("services: {}\n"))
        self.assertEqual(rt.choose_deploy_target(rt.backend_reference(java), rt.backend_reference(rust)),
                         "ansible-deploy-backend-upgrade")

    def test_deploy_runs_the_preflight_before_ansible(self):
        shell = self.FakeShell()
        self.deploy(shell)
        self.assertEqual([kind for kind, _ in shell.events], ["run", "run", "act"])
        self.assertEqual(shell.events[-1][1], ["make", "ansible-deploy", "SKIP_DEPLOY_PREFLIGHT=1"])

    def test_broken_docs_never_reach_ansible(self):
        shell = self.FakeShell(failing="docs-site")
        with self.assertRaises(SystemExit):
            self.deploy(shell)
        self.assertNotIn("act", [kind for kind, _ in shell.events])

    def test_makefile_deploy_targets_run_the_preflight(self):
        makefile = (rt.ROOT / "Makefile").read_text()
        for target in ("ansible-deploy", "ansible-deploy-backend-upgrade", "ansible-reset-demo-state"):
            self.assertIn(f"\n{target}: deploy-preflight\n", makefile)
        self.assertIn("python3 scripts/release-train.py preflight", makefile)
        self.assertEqual(rt.build_parser().parse_args(["preflight"]).command, "preflight")
