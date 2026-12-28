from __future__ import annotations

import io
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "checks/upstream_diff.py"
sys.path.insert(0, str(SCRIPT.parent))
import upstream_diff

CLI_PARSER = """pub const VERB_SPECS: [VerbSpec; 2] = [
    VerbSpec { kind: CommandVerb.Build, verb: "build", args_help: "[ENTRY] [-o OUT] [--emit exe|dylib|ir] [--emit-header PATH] [--target TRIPLE]", flags: "--emit= --target=" },
    VerbSpec { kind: CommandVerb.Run, verb: "run", args_help: "[--target TRIPLE]", flags: "--target=" },
]
"""
TARGET_PROFILES = """priv fn target_names(t: LlvmTarget) -> (str, str) {
    match t {
        LlvmTarget.Aarch64MacOs => ("macos-arm64", "aarch64-apple-darwin"),
        LlvmTarget.Aarch64WatchosSimulator =>
            ("watchos-sim-arm64", "arm64-apple-watchos10.4-simulator"),
    }
}

pub fn TargetProfile.exe_ext(p: TargetProfile) -> str {
    match p.obj_format {
        ObjFormat.Coff => ".exe",
    }
}
"""
UI_MANIFEST = """/// `ui`: the toolkit; `libs: ["doc"]` here is prose.
Package {
    name: "ui"
    deps: [Dep { name: "abi" }, Dep { name: "ui.doc" }]
    ffi: .Some { value: Ffi {
        common: Link { include_dirs: ["."] }
        macos: Link { frameworks: ["AppKit"] }
        // libs: ["commented"]
        linux: Link {
            c_flags: ["-std=c23", "-I/usr/include/freetype2"]
            libs: [
                "m",
                "optional=wayland-client", // the compositor
            ]
            ld_flags: ["-L/usr/local/lib"]
        }
        windows: Link { libs: ["d3d12"] }
    } }
}
"""
LIBRARIES = [("linux", "m"), ("linux", "optional=wayland-client"), ("windows", "d3d12")]
SOURCE = {
    "compiler/codegen/target_profile.blood": TARGET_PROFILES,
    "compiler/drive/cli_parse.blood": CLI_PARSER,
    "editors/README.md": "Editors",
    "editors/nvim/ftdetect/blood.lua": "one",
    "editors/tree-sitter/grammar.js": "one",
    "pkg/ui/desktop/package.blood": 'Package { ffi: Ffi { windows: Link { libs: ["user32"] } } }',
    "pkg/ui/package.blood": UI_MANIFEST,
}
ASSETS = ("SHA256SUMS.txt", "blood-{}-linux-x86_64.tar.gz", "blood-{}-macos-arm64.tar.gz")
EXECUTABLES = ("./blood", "blood-dev")
PINS = {"default": "0.0.10", "releases": {"0.0.8": {}, "0.0.9": {}, "0.0.10": {}, "0.0.11": {}}}


class UpstreamDiffTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.previous = self.release("1.2.3")

    def release(
        self,
        version: str,
        source: dict[str, str | None] = {},
        assets: tuple[str, ...] = ASSETS,
        executables: tuple[str, ...] = EXECUTABLES,
    ) -> upstream_diff.Release:
        root = Path(tempfile.mkdtemp(dir=self.directory))
        release = upstream_diff.Release(version, root / "source", root / "archive.tar.gz", root / "release.json")
        for name, text in {**SOURCE, **source}.items():
            if text is not None:
                path = release.source / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text, encoding="utf-8")
        release.metadata.write_text(json.dumps({"assets": [{"name": name.format(version)} for name in assets]}), encoding="utf-8")
        store = f"std-store/k2-std/{version}/libblood_rt_dev-{version}.so"
        with tarfile.open(release.archive, "w:gz") as archive:
            for name, mode in {"share": 0o755, "share/README": 0o644, store: 0o755, **dict.fromkeys(executables, 0o755)}.items():
                member = tarfile.TarInfo(name)
                member.type = tarfile.DIRTYPE if name == "share" else tarfile.REGTYPE
                member.mode = mode
                archive.addfile(member, io.BytesIO())
        return release

    def changes(self, current: upstream_diff.Release) -> list[str]:
        report = upstream_diff.render_report(self.previous, current)
        return [line for line in report.splitlines() if line.startswith(("###", "-"))]

    def assert_unreadable(self, message: str, **changes: object) -> None:
        with self.assertRaisesRegex(upstream_diff.UpstreamDiffError, message):
            upstream_diff.render_report(self.previous, self.release("1.2.4", **changes))

    def command(self, *arguments: str | Path, cwd: Path = ROOT) -> subprocess.CompletedProcess[str]:
        return subprocess.run([sys.executable, "-I", "-B", SCRIPT, *arguments], cwd=cwd, capture_output=True, text=True)

    def test_is_silent_when_only_versions_hashes_contents_docs_and_tests_changed(self) -> None:
        current = self.release(
            "1.2.4",
            {
                "compiler/codegen/target_profile.blood": TARGET_PROFILES.replace("watchos10.4", "watchos11.0"),
                "editors/nvim/README.md": "Neovim",
                "editors/nvim/ftdetect/blood.lua": "two",
                "editors/nvim/test/indent.lua": "new",
                "editors/tree-sitter/test/corpus/regression.txt": "new",
                "std/env.blood": 'std.env.get("BLOOD_NEW_VARIABLE")',
            },
        )
        self.assertEqual(upstream_diff.render_report(self.previous, current), "")
        result = self.command("report", "--previous", *self.previous, "--current", *current)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, "", ""))

    def test_reports_every_surface(self) -> None:
        current = self.release(
            "1.2.4",
            {
                "compiler/codegen/target_profile.blood": TARGET_PROFILES.replace('"macos-arm64"', '"macos-aarch64"'),
                "compiler/drive/cli_parse.blood": CLI_PARSER.replace("dylib|ir", "dylib|wasm|ir"),
                "editors/nvim/ftdetect/blood.lua": None,
                "editors/nvim/queries/blood/folds.scm": "new",
                "editors/nvim/queries/blood/highlights.scm": "new",
                "editors/sublime/README.md": "new",
                "editors/tree-sitter/tree-sitter.json": "new",
                "pkg/ui/desktop/package.blood": None,
                "pkg/ui/package.blood": UI_MANIFEST.replace('"m",', '"m", "optional=wayland-cursor"'),
            },
            assets=(*ASSETS, "blood-{}-windows-x86_64.zip"),
            executables=("blood", "bin/bloodfmt"),
        )
        self.assertEqual(
            self.changes(current),
            [
                "### Editor support",
                "- Added `editors/nvim/queries/`",
                "- Added `editors/sublime/`",
                "- Added `editors/tree-sitter/tree-sitter.json`",
                "- Removed `editors/nvim/ftdetect/`",
                "### Release assets",
                "- Added `blood-<version>-windows-x86_64.zip`",
                "### Archive executables",
                "- Added `bin/bloodfmt`",
                "- Removed `blood-dev`",
                "### Native libraries",
                "- Added `pkg/ui/package.blood linux: optional=wayland-cursor`",
                "- Removed `pkg/ui/desktop/package.blood windows: user32`",
                "### Compiler outputs and targets",
                "- Added `--emit=wasm`",
                "- Added `--target=macos-aarch64`",
                "- Removed `--target=macos-arm64`",
            ],
        )

    def test_reports_flags_that_replace_emit(self) -> None:
        plain = self.previous
        for group in ("[--emit exe|dylib|ir | --export-rt]", "[--export-rt | --emit exe|dylib|ir]"):
            with self.subTest(group=group):
                parser = CLI_PARSER.replace("[--emit exe|dylib|ir]", group)
                grouped = self.release("1.2.4", {"compiler/drive/cli_parse.blood": parser})
                self.previous = plain
                self.assertEqual(self.changes(grouped), ["### Compiler outputs and targets", "- Added `--export-rt`"])
                self.previous = grouped
                self.assertEqual(self.changes(plain), ["### Compiler outputs and targets", "- Removed `--export-rt`"])

    def test_reads_every_alternative_to_emit(self) -> None:
        parser = CLI_PARSER.replace("[--emit exe|dylib|ir]", "[--export-rt | --emit exe|wasm32-wasi | --emit-ir | --check]")
        self.assertEqual(
            upstream_diff.build_outputs(self.release("1.2.4", {"compiler/drive/cli_parse.blood": parser})),
            {
                "--check",
                "--emit-ir",
                "--emit=exe",
                "--emit=wasm32-wasi",
                "--export-rt",
                "--target=macos-arm64",
                "--target=watchos-sim-arm64",
            },
        )

    def test_links_the_releases_and_their_diff(self) -> None:
        report = upstream_diff.render_report(self.previous, self.release("1.2.4", {"editors/helix/languages.toml": "new"}))
        for link in ("releases/tag/v1.2.3", "releases/tag/v1.2.4", "compare/v1.2.3...v1.2.4"):
            self.assertIn(f"(https://github.com/anomalyco/blood/{link})", report)

    def test_reads_only_declared_libraries(self) -> None:
        self.assertEqual(list(upstream_diff.declared_libraries(UI_MANIFEST)), LIBRARIES)

    def test_refuses_libraries_it_cannot_read(self) -> None:
        for libraries in ("UI_LIBS", '[Library { name: "m" }]', '["$name"]', '.Some { value: ["m"] }'):
            with self.subTest(libraries=libraries):
                manifest = f"Package {{ ffi: Ffi {{ linux: Link {{ libs: {libraries} }} }} }}"
                self.assert_unreadable("pkg/ui/package.blood: `libs` holds", source={"pkg/ui/package.blood": manifest})

    def test_refuses_a_surface_that_upstream_moved(self) -> None:
        cli, profiles = "compiler/drive/cli_parse.blood", "compiler/codegen/target_profile.blood"
        for message, source in (
            ("usage of `blood build`.* 0 times", {cli: CLI_PARSER.replace('verb: "build"', 'verb: "make"')}),
            ("`--emit` .* 0 times", {cli: CLI_PARSER.replace("--emit exe", "--output exe")}),
            ("`fn target_names`.* 0 times", {profiles: TARGET_PROFILES.replace("target_names", "names")}),
            ("found no targets", {profiles: "pub fn target_names(t: Target) -> (str, str) {\n    return TABLE[t]\n}\n"}),
            ("read 1 of the 2 targets", {profiles: TARGET_PROFILES.replace('("macos-arm64", "aarch64-apple-darwin")', "macos()")}),
            ("Native libraries .* found nothing", {"pkg/ui/package.blood": None, "pkg/ui/desktop/package.blood": None}),
            ("Editor support .* found nothing", {name: None for name in SOURCE if name.startswith("editors/")}),
        ):
            with self.subTest(message=message):
                self.assert_unreadable(message, source=source)
        self.assert_unreadable("Release assets .* found nothing", assets=())
        self.assert_unreadable("Archive executables .* found nothing", executables=())

    def test_refuses_an_emit_group_it_cannot_read(self) -> None:
        for message, groups in (
            (
                "cannot read the `--emit` group",
                (
                    "[--emit]",
                    "[--emit ]",
                    "[--emit=exe|ir]",
                    "[--emit exe||ir]",
                    "[--emit |exe]",
                    "[--emit exe|]",
                    "[--emit exe ir]",
                    "[--emit exe|obj[=DIR]]",
                    "[--emit exe|obj[=DIR] | --export-rt]",
                    "[--emit | --export-rt]",
                    "[--export-rt | --emit]",
                    "[--emit exe|ir|--export-rt]",
                    "[--emit exe|ir | --export-rt PATH]",
                    "[--export-rt PATH | --emit exe|ir]",
                    "[--emit exe|ir | --export-rt=PATH]",
                    "[--emit exe|ir | --export-rt=]",
                    "[--emit exe|ir | export-rt]",
                    "[--emit exe|ir | --]",
                    "[--emit exe|ir | ]",
                    "[ | --emit exe|ir]",
                    "[--emit exe|ir |  | --export-rt]",
                    "[--emit exe|ir --export-rt]",
                    "[[--emit exe|ir | --export-rt] | --check]",
                    "[--check | [--emit exe|ir | --export-rt]]",
                    "[--foo [--emit exe|ir] --bar]",
                    "[--emit exe|ir]...",
                    "[[--emit exe|ir]",
                    "[--emit exe|ir]]",
                    "--emit exe|ir",
                ),
            ),
            (
                "`--emit` .* 2 times",
                (
                    "[--emit exe] [--emit ir]",
                    "[--emit exe | --emit ir]",
                    "[--emit exe|ir] [--export-rt | --emit obj PATH]",
                ),
            ),
            ("`--emit` .* 0 times", ("", "[--export-rt]", "[--emit-kind exe|ir]", "[--emit-header exe|ir | --export-rt]")),
        ):
            for group in groups:
                with self.subTest(group=group):
                    parser = CLI_PARSER.replace("[--emit exe|dylib|ir]", group)
                    self.assert_unreadable(message, source={"compiler/drive/cli_parse.blood": parser})

    def test_upstream_names_cannot_leave_their_code_span(self) -> None:
        self.assertEqual(upstream_diff.code_span("a`@team`\n# b"), "`a?@team??# b`")

    def test_command_reports_a_failure_only_on_stderr(self) -> None:
        current = self.release("1.2.4", {"compiler/drive/cli_parse.blood": None})
        result = self.command("report", "--previous", *self.previous, "--current", *current)
        self.assertEqual((result.returncode, result.stdout), (1, ""))
        self.assertIn("compiler/drive/cli_parse.blood", result.stderr)

    def test_compares_a_new_default_with_the_default_it_replaced(self) -> None:
        backfilled = {**PINS, "default": "0.0.11"}
        self.assertEqual(upstream_diff.newly_pinned(backfilled, {**PINS, "default": "0.0.9"}), ("0.0.9", "0.0.11"))

    def test_skips_a_push_that_does_not_advance_the_default(self) -> None:
        self.assertIsNone(upstream_diff.newly_pinned(PINS, PINS))
        self.assertIsNone(upstream_diff.newly_pinned(PINS, {**PINS, "default": "0.0.11"}))

    def test_chooses_the_releases_for_a_manual_comparison(self) -> None:
        for version, previous, pair in (
            ("", "", ("0.0.9", "0.0.10")),
            ("v0.0.11", "", ("0.0.10", "0.0.11")),
            ("", "v0.0.8", ("0.0.8", "0.0.10")),
        ):
            with self.subTest(version=version, previous=previous):
                self.assertEqual(upstream_diff.requested_pair(PINS, version, previous), pair)

    def test_refuses_releases_it_cannot_compare(self) -> None:
        for version, previous in (("0.0.8", ""), ("9.9.9", ""), ("", "9.9.9"), ("0.0.9", "0.0.10"), ("0.0.9", "0.0.9")):
            with self.subTest(version=version, previous=previous), self.assertRaises(upstream_diff.UpstreamDiffError):
                upstream_diff.requested_pair(PINS, version, previous)

    def test_plan_command_prints_the_pair_or_nothing(self) -> None:
        pins, before = self.directory / upstream_diff.PINS, self.directory / "before.json"
        pins.parent.mkdir()
        pins.write_text(json.dumps(PINS), encoding="utf-8")
        for default, output in (("0.0.8", "0.0.8 0.0.10\n"), ("0.0.10", "")):
            with self.subTest(default=default):
                before.write_text(json.dumps({**PINS, "default": default}), encoding="utf-8")
                result = self.command("plan", "--before", before, cwd=self.directory)
                self.assertEqual((result.returncode, result.stdout, result.stderr), (0, output, ""))


if __name__ == "__main__":
    unittest.main()
