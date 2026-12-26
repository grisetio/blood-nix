from __future__ import annotations

import contextlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "checks"))
import ui_workspace

FAKE_BLOOD = """#!{python} -ISB
import json, os, sys
from pathlib import Path
*command, name = sys.argv[1:]
home = Path(os.environ["HOME"])
with open({log!r}, "a") as log:
    isolated = home.is_dir() and not any(home.iterdir()) and os.environ["BLOOD_OFFLINE"] == "1"
    log.write(json.dumps(dict(command=command, name=name, cwd=os.getcwd(), isolated=isolated)) + "\\n")
stdout, status = json.loads(Path({replies!r}).read_text())[name]
print(stdout)
raise SystemExit(status)
"""

PACKAGES = {
    "abi": ("pkg/abi", []),
    "color": ("pkg/color", []),
    "gpu": ("pkg/gpu", []),
    "motion": ("pkg/motion", []),
    "ui": ("pkg/ui", ["abi", "color", "gpu", "motion", "ui.plan", "ui.tokens"]),
    "ui.examples": ("pkg/ui/examples", ["motion", "ui", "ui.tokens"]),
    "ui.plan": ("pkg/ui/plan", ["gpu"]),
    "ui.tokens": ("pkg/ui/tokens", []),
    "verify": ("pkg/verify", []),
}
UI_MEMBERS = ["pkg/abi", "pkg/color", "pkg/gpu", "pkg/motion", "pkg/ui", "pkg/ui/plan", "pkg/ui/tokens", "pkg/verify"]
COPY = 'cp -r --no-preserve=mode "$source"/pkg/{abi,color,gpu,motion,ui,verify} pkg/'
OLD_COPY = 'cp -r --no-preserve=mode "$source"/pkg/{abi,ui,verify} pkg/'
OLD_MEMBERS = ["app", "pkg/abi", "pkg/ui", "pkg/ui/plan", "pkg/ui/tokens", "pkg/verify"]


def info(name: str, path: object, deps: object, **overrides: object) -> dict[str, object]:
    return {"ok": True, "name": name, "source": {"kind": "workspace", "path": path}, "deps": deps, **overrides}


def workspace_block(members: list[str]) -> str:
    return f"```blood\nWorkspace {{\n    members: {json.dumps(members)}\n}}\n```\n"


def readme(copy: str = COPY, members: list[str] | None = None) -> str:
    return (
        "## Build a Blood package\n\n"
        f"### C libraries\n\n{workspace_block(['decoy'])}\n"
        f"### Native UI\n\n```sh\n# a shell comment, not a heading\nmkdir -p pkg\n{copy}\n```\n\n"
        f"Then list the packages.\n\n{workspace_block(['app', *UI_MEMBERS] if members is None else members)}\n"
        f"### Dev shell\n\n```sh\n{OLD_COPY}\n```\n"
    )


def paths(*members: str) -> list[PurePosixPath]:
    return [PurePosixPath(member) for member in members]


class UiWorkspaceTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.log = self.root / "log"
        self.replies = self.root / "replies.json"
        self.out = self.root / "out"
        self.source = self.root / "source"
        self.source.mkdir()
        self.blood = self.root / "blood"
        self.blood.write_text(FAKE_BLOOD.format(python=sys.executable, log=str(self.log), replies=str(self.replies)))
        self.blood.chmod(0o755)
        for path, _ in PACKAGES.values():
            (self.source / path).mkdir(parents=True, exist_ok=True)
            (self.source / path / "package.blood").write_text(path)
        self.reply({})

    def reply(self, overrides: dict[str, tuple[object, int]]) -> None:
        described = {name: (info(name, path, deps), 0) for name, (path, deps) in PACKAGES.items()}
        replies = {
            name: (answer if isinstance(answer, str) else json.dumps(answer), status)
            for name, (answer, status) in (described | overrides).items()
        }
        self.replies.write_text(json.dumps(replies))

    def resolve(self, *roots: str) -> list[str]:
        return [str(member) for member in ui_workspace.resolve_members(self.blood, self.source, list(roots))]

    def assert_refused(self, message: str, *roots: str) -> None:
        with self.assertRaisesRegex(ui_workspace.WorkspaceError, message):
            self.resolve(*roots)

    def command(self, command: str, option: str, value: Path, *roots: str) -> tuple[int, str]:
        arguments = [command, "--blood", str(self.blood), "--source", str(self.source), option, str(value), *roots]
        with contextlib.redirect_stderr(io.StringIO()) as errors:
            status = ui_workspace.main(arguments)
        return status, errors.getvalue()

    def check_readme(self, markdown: str) -> tuple[int, str]:
        path = self.root / "nix.md"
        path.write_text(markdown, encoding="utf-8")
        return self.command("check-readme", "--readme", path, "ui", "verify")

    def test_resolves_every_transitive_dependency_once(self) -> None:
        self.assertEqual(self.resolve("ui", "verify"), UI_MEMBERS)
        calls = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertEqual(sorted(call["name"] for call in calls), sorted(set(PACKAGES) - {"ui.examples"}))
        for call in calls:
            self.assertEqual(call["command"], ["--json", "pkg", "info"])
            self.assertEqual(call["cwd"], str(self.source))
            self.assertTrue(call["isolated"])

    def test_resolves_only_what_the_roots_need(self) -> None:
        self.assertEqual(self.resolve("ui.plan"), ["pkg/gpu", "pkg/ui/plan"])

    def test_resolves_a_dependency_cycle(self) -> None:
        self.reply({"gpu": (info("gpu", "pkg/gpu", ["ui.plan"]), 0)})
        self.assertEqual(self.resolve("ui.plan"), ["pkg/gpu", "pkg/ui/plan"])

    def test_refuses_a_failed_query(self) -> None:
        for reply, status, message in (
            ({"ok": False, "error": "package 'gpu' not found"}, 1, "package 'gpu' not found"),
            (info("gpu", "pkg/gpu", [], ok=False), 0, "did not describe gpu"),
            (info("gpu", "pkg/gpu", [], ok=1), 0, "did not describe gpu"),
            (info("gpu", "pkg/gpu", []), 1, "status 1"),
            (info("motion", "pkg/motion", []), 0, "did not describe gpu"),
            ([], 0, "did not describe gpu"),
            ("not json", 0, "printed no JSON"),
        ):
            with self.subTest(reply=reply, status=status):
                self.reply({"gpu": (reply, status)})
                self.assert_refused(message, "ui")

    def test_refuses_a_package_from_outside_the_workspace(self) -> None:
        for origin in ({"kind": "git", "path": "pkg/gpu"}, {"path": "pkg/gpu"}, "workspace", None):
            with self.subTest(origin=origin):
                self.reply({"gpu": (info("gpu", "pkg/gpu", [], source=origin), 0)})
                self.assert_refused("gpu is not a workspace package", "ui")

    def test_refuses_dependencies_that_are_not_names(self) -> None:
        for deps in (None, "abi", [{"name": "abi"}]):
            with self.subTest(deps=deps):
                self.reply({"gpu": (info("gpu", "pkg/gpu", deps), 0)})
                self.assert_refused("dependencies of gpu", "ui")

    def test_refuses_paths_that_are_not_clean_and_relative(self) -> None:
        absolute = str(self.source / "pkg/gpu")
        for path in (absolute, "../source/pkg/gpu", "pkg/../pkg/gpu", "./pkg/gpu", "pkg//gpu", "pkg/gpu/", "pkg/*", ".", "", None):
            with self.subTest(path=path):
                self.reply({"gpu": (info("gpu", path, []), 0)})
                self.assert_refused("path of gpu is not a clean relative path", "ui")

    def test_refuses_paths_that_lead_nowhere_or_outside(self) -> None:
        outside = self.root / "outside"
        outside.mkdir()
        (self.source / "escape").symlink_to(outside)
        (self.source / "itself").symlink_to(self.source)
        (self.source / "file").write_text("")
        for path, message in (("escape", "outside"), ("itself", "outside"), ("missing", "does not exist"), ("file", "not a directory")):
            with self.subTest(path=path):
                self.reply({"gpu": (info("gpu", path, []), 0)})
                self.assert_refused(message, "ui")

    def test_copies_an_ancestor_instead_of_its_members(self) -> None:
        members = paths("pkg/ui/tokens", "pkg/ui-kit", "pkg/ui", "pkg/abi", "pkg/ui/a/b", "pkg/uint", "apps/x/y")
        self.assertEqual(ui_workspace.copy_roots(members), paths("apps/x/y", "pkg/abi", "pkg/ui", "pkg/ui-kit", "pkg/uint"))

    def test_keeps_nested_members_apart_when_no_member_contains_them(self) -> None:
        members = paths("pkg/ui/plan", "pkg/ui/tokens")
        self.assertEqual(ui_workspace.copy_roots(members), members)

    def test_stage_copies_the_packages_of_a_read_only_source(self) -> None:
        directories = [Path(directory) for directory, _, _ in os.walk(self.source)]
        for directory in directories:
            directory.chmod(0o555)
            self.addCleanup(directory.chmod, 0o755)
        self.assertEqual(self.command("stage", "--out", self.out, "ui.examples"), (0, ""))
        members = sorted([*UI_MEMBERS[:-1], "pkg/ui/examples"])
        self.assertEqual((self.out / "workspace.blood").read_text(), f"Workspace {{\n    members: {json.dumps(members)}\n}}\n")
        self.assertEqual(sorted(path.name for path in (self.out / "pkg").iterdir()), ["abi", "color", "gpu", "motion", "ui"])
        for member in members:
            self.assertEqual((self.out / member / "package.blood").read_text(), member)

    def test_stage_replaces_links_inside_the_source_with_their_contents(self) -> None:
        (self.source / "pkg/ui/linked.blood").symlink_to(self.source / "pkg/abi/package.blood")
        (self.source / "pkg/ui/linked").symlink_to("../verify")
        self.assertEqual(self.command("stage", "--out", self.out, "ui"), (0, ""))
        self.assertEqual((self.out / "pkg/ui/linked.blood").read_text(), "pkg/abi")
        self.assertEqual((self.out / "pkg/ui/linked/package.blood").read_text(), "pkg/verify")
        self.assertFalse(any(path.is_symlink() for path in self.out.rglob("*")))

    def test_stage_refuses_links_out_of_the_source(self) -> None:
        secret = self.root / "secret"
        secret.write_text("secret")
        (self.source / "pkg/verify/leak").symlink_to(secret)
        (self.source / "pkg/ui/linked").symlink_to("../verify")
        status, errors = self.command("stage", "--out", self.out, "ui")
        self.assertEqual(status, 1)
        self.assertIn("ui-workspace:", errors)
        self.assertIn(f"outside {self.source}", errors)
        self.assertFalse((self.out / "workspace.blood").exists())

    def test_stage_reports_a_failed_query_and_writes_nothing(self) -> None:
        self.reply({"gpu": ({"ok": False, "error": "package 'gpu' not found"}, 1)})
        status, errors = self.command("stage", "--out", self.out, "ui")
        self.assertEqual(status, 1)
        self.assertIn("package 'gpu' not found", errors)
        self.assertFalse(self.out.exists())

    def test_accepts_a_readme_that_matches(self) -> None:
        self.assertEqual(self.check_readme(readme()), (0, ""))

    def test_refuses_the_readme_from_before_ui_needed_color_gpu_and_motion(self) -> None:
        status, errors = self.check_readme(readme(OLD_COPY, OLD_MEMBERS))
        self.assertEqual(status, 1)
        for package in ("pkg/color", "pkg/gpu", "pkg/motion"):
            self.assertEqual(errors.splitlines().count(f"+{package}"), 2)

    def test_refuses_each_difference(self) -> None:
        members = ["app", *UI_MEMBERS]
        for name, markdown, difference in (
            ("missing copy", readme(COPY.replace("gpu,", "")), "+pkg/gpu"),
            ("extra copy", readme(COPY.replace("gpu,", "gpu,kv,")), "-pkg/kv"),
            ("repeated copy", readme(COPY.replace("gpu,", "gpu,gpu,")), "-pkg/gpu"),
            ("missing member", readme(members=[member for member in members if member != "pkg/ui/plan"]), "+pkg/ui/plan"),
            ("extra member", readme(members=[*members, "pkg/ui/examples"]), "-pkg/ui/examples"),
            ("missing app", readme(members=UI_MEMBERS), "+app"),
        ):
            with self.subTest(name=name):
                status, errors = self.check_readme(markdown)
                self.assertEqual(status, 1)
                self.assertIn(difference, errors.splitlines())

    def test_refuses_a_readme_it_cannot_read(self) -> None:
        native_ui = "### Native UI"
        for name, markdown, message in (
            ("no section", readme().replace(native_ui, "### Desktop UI"), "section, found 0"),
            ("two sections", readme() + readme(), "section, found 2"),
            ("section only in a code block", f"```md\n{native_ui}\n```\n", "section, found 0"),
            ("no copy command", readme(copy=""), "pkg/ command in '### Native UI', found 0"),
            ("two copy commands", readme(copy=f"{COPY}\n{COPY}"), "pkg/ command in '### Native UI', found 2"),
            ("copy that flattens a nested directory", readme(COPY.replace("ui,", "ui/plan,")), "pkg/ command in '### Native UI', found 0"),
            ("no workspace", f"{native_ui}\n\n```sh\n{COPY}\n```\n", "block in '### Native UI', found 0"),
            ("invalid members", readme().replace('"app", ', "app, "), "cannot read the workspace members"),
            ("members that are not strings", readme().replace('"app", ', "1, "), "not all strings"),
            ("unclosed code block", f"{native_ui}\n\n```sh\n{COPY}\n", "never closed"),
        ):
            with self.subTest(name=name):
                status, errors = self.check_readme(markdown)
                self.assertEqual(status, 1)
                self.assertIn(message, errors)

    def test_repository_readme_copies_exactly_the_packages_it_lists(self) -> None:
        blocks = ui_workspace.section_code_blocks((ROOT / "README.md").read_text(encoding="utf-8"))
        app, *members = ui_workspace.documented_members(blocks)
        self.assertEqual(app, "app")
        self.assertIn("pkg/ui", members)
        self.assertEqual(ui_workspace.documented_copies(blocks), [str(root) for root in ui_workspace.copy_roots(paths(*members))])


if __name__ == "__main__":
    unittest.main()
