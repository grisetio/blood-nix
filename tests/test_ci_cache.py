from __future__ import annotations

import base64
from collections.abc import Callable
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from typing import Any
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "checks"))
import ci_cache
from ci_cache import PathInfo

APP = f"{'a' * 32}-app-1.0"
APP_DOC = f"{'b' * 32}-app-1.0-doc"
SOURCE = f"{'c' * 32}-source.tar.gz"
OLD_APP = f"{'d' * 32}-app-0.9"
SIGNED = f"{'f' * 32}-glibc-2.44"
SOURCE_CA = "fixed:r:sha256:0000000000000000000000000000000000000000000000000000"

FAKE_NIX = """#!{python} -ISB
import json, sys
from pathlib import Path
root, arguments = Path({root!r}), sys.argv[1:]
with (root / "calls").open("a") as calls:
    print(json.dumps([Path(sys.argv[0]).name, *arguments]), file=calls)
state = json.loads((root / "state.json").read_text())
if arguments[:2] == ["derivation", "show"]:
    if "missing" in arguments:
        sys.exit("error: flake does not provide attribute 'missing'")
    print(json.dumps(state["derivations"]))
elif arguments[:2] == ["path-info", "--json"]:
    if "--json-format" in arguments and state["legacy"]:
        sys.exit("error: unrecognised flag '--json-format'")
    paths = [argument for argument in arguments if argument.startswith("/")]
    infos = {{path: state["infos"].get(Path(path).name) for path in paths}}
    if state["legacy"]:
        print(json.dumps([{{"path": path, **(info or {{"valid": False}})}} for path, info in infos.items()]))
    else:
        print(json.dumps(infos))
elif arguments[0] == "--dump":
    sys.stdout.write(Path(arguments[1]).read_text())
else:
    sys.exit(f"unexpected arguments: {{arguments}}")
"""

ROUNDTRIP = """
let
  build = name: script: attributes:
    derivation ({
        inherit name;
        system = builtins.currentSystem;
        builder = "/bin/sh";
        args = ["-c" script];
      }
      // attributes);
  fixed = build "ci-cache-test-fixed" "echo fixed > $out" {
    outputHashAlgo = "sha256";
    outputHashMode = "flat";
    outputHash = builtins.hashString "sha256" "fixed\\n";
  };
  library = build "ci-cache-test-library" "echo ${fixed} > $out" {};
in
  build "ci-cache-test-app" "echo ${library} > $out" {}
"""


def nar_hash(content: str) -> str:
    return f"sha256-{base64.b64encode(hashlib.sha256(content.encode()).digest()).decode()}"


def entry(name: str, content: str, references: tuple[str, ...] = (), ca: str | None = None) -> PathInfo:
    return PathInfo(name, nar_hash(content), len(content), references, ca)


def info(content: str, references: tuple[str, ...] = (), signatures: tuple[str, ...] = (), ca: str | None = None) -> dict[str, Any]:
    return {
        "ca": ca,
        "narHash": nar_hash(content),
        "narSize": len(content),
        "references": [f"{ci_cache.STORE_DIR}/{name}" for name in references],
        "signatures": list(signatures),
    }


def derivation(**outputs: str) -> dict[str, Any]:
    paths = {output: f"{ci_cache.STORE_DIR}/{name}" for output, name in outputs.items()}
    return {"env": paths, "outputs": {output: {"path": path} for output, path in paths.items()}}


def fixed_output_derivation(name: str) -> dict[str, Any]:
    return {"env": {"out": f"{ci_cache.STORE_DIR}/{name}"}, "outputs": {"out": {"hash": nar_hash(name), "method": "nar"}}}


def snapshot(directory: Path) -> dict[str, str]:
    return {
        str(path.relative_to(directory)): f"link to {path.readlink()}" if path.is_symlink() else path.read_text(errors="replace")
        for path in directory.rglob("*")
        if path.is_file()
    }


class ParseTest(unittest.TestCase):
    def test_reads_every_output_from_each_derivation_format(self) -> None:
        legacy = {
            f"/nix/store/{'0' * 32}-app-1.0.drv": derivation(out=APP, doc=APP_DOC),
            f"/nix/store/{'1' * 32}-source.tar.gz.drv": derivation(out=SOURCE),
        }
        version_4 = {
            "version": 4,
            "derivations": {
                f"{'0' * 32}-app-1.0.drv": {
                    "env": {},
                    "outputs": {"out": {"path": APP}, "doc": {"path": f"/nix/store/{APP_DOC}"}},
                },
                f"{'1' * 32}-source.tar.gz.drv": fixed_output_derivation(SOURCE),
            },
        }
        for name, document in (("legacy", legacy), ("version 4", version_4)):
            with self.subTest(name):
                self.assertEqual(ci_cache.parse_derivation_outputs(document), {APP, APP_DOC, SOURCE})

    def test_rejects_an_output_without_a_static_path(self) -> None:
        floating = {"env": {"out": f"/{'1' * 52}"}, "outputs": {"out": {"hashAlgo": "sha256", "method": "nar"}}}
        with self.assertRaisesRegex(ci_cache.CacheError, "expected a store path"):
            ci_cache.parse_derivation_outputs({"version": 4, "derivations": {"floating.drv": floating}})

    def test_selects_valid_unsigned_paths_from_each_path_info_format(self) -> None:
        infos = {APP: info("app", (APP, SIGNED)), SIGNED: info("glibc", signatures=("cache.nixos.org-1:signature",))}
        dictionary = {**{f"/nix/store/{name}": value for name, value in infos.items()}, f"/nix/store/{SOURCE}": None}
        unsigned_without_key = {key: value for key, value in infos[APP].items() if key not in ("ca", "signatures")}
        legacy = [
            {"path": f"/nix/store/{APP}", **unsigned_without_key},
            {"path": f"/nix/store/{SIGNED}", **infos[SIGNED]},
            {"path": f"/nix/store/{SOURCE}", "valid": False},
        ]
        for name, document in (("dictionary", dictionary), ("list", legacy)):
            with self.subTest(name):
                self.assertEqual(ci_cache.parse_unsigned_paths(document), [entry(APP, "app", (APP, SIGNED))])


class NarinfoTest(unittest.TestCase):
    def test_formats_references_and_content_address(self) -> None:
        common = f"Compression: none\nNarHash: {nar_hash('app')}\nNarSize: 3\n"
        self.assertEqual(
            entry(APP, "app", (APP, SIGNED)).narinfo(),
            f"StorePath: /nix/store/{APP}\nURL: nar/{'a' * 32}.nar\n{common}References: {APP} {SIGNED}\n",
        )
        self.assertEqual(
            entry(SOURCE, "app", ca=SOURCE_CA).narinfo(),
            f"StorePath: /nix/store/{SOURCE}\nURL: nar/{'c' * 32}.nar\n{common}CA: {SOURCE_CA}\nReferences: \n",
        )

    def test_parses_only_complete_narinfos(self) -> None:
        for expected in (entry(APP, "app", (APP, SIGNED)), entry(SOURCE, "source", ca=SOURCE_CA)):
            narinfo = expected.narinfo()
            self.assertEqual(PathInfo.parse(narinfo), expected)
            for length in range(len(narinfo)):
                with self.subTest(expected.name, length=length), self.assertRaises(ci_cache.CacheError):
                    PathInfo.parse(narinfo[:length])

    def test_rejects_malformed_fields(self) -> None:
        narinfo = entry(APP, "app", (SIGNED,)).narinfo()
        for old, new in (
            (f"StorePath: /nix/store/{APP}\n", ""),
            (f"StorePath: /nix/store/{APP}", f"StorePath: {APP}"),
            (f"StorePath: /nix/store/{APP}", "StorePath: /nix/store/app"),
            (f"URL: nar/{'a' * 32}.nar\n", ""),
            (f"URL: nar/{'a' * 32}.nar", f"URL: nar/{'b' * 32}.nar"),
            (f"URL: nar/{'a' * 32}.nar", f"URL: nar/../{'a' * 32}.nar"),
            ("Compression: none\n", ""),
            ("Compression: none", "Compression: xz"),
            (f"NarHash: {nar_hash('app')}\n", ""),
            ("NarSize: 3\n", ""),
            ("NarSize: 3", "NarSize: "),
            ("NarSize: 3", "NarSize: three"),
            ("NarSize: 3", "NarSize: 03"),
            ("NarSize: 3", "NarSize: 3.0"),
            ("NarSize: 3\n", "NarSize: 3\nNarSize: 3\n"),
            (f"References: {SIGNED}\n", ""),
            (f"References: {SIGNED}", "References: glibc"),
            (f"References: {SIGNED}\n", f"References: {SIGNED}\nSig: unknown\n"),
            ("\n", "\r\n"),
        ):
            with self.subTest(old=old, new=new), self.assertRaises(ci_cache.CacheError):
                self.assertIn(old, narinfo)
                PathInfo.parse(narinfo.replace(old, new))


class RefreshTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.cache = self.root / "cache"
        self.store = self.root / "store"
        self.store.mkdir()
        binaries = self.root / "bin"
        binaries.mkdir()
        for name in ("nix", "nix-store"):
            (binaries / name).write_text(FAKE_NIX.format(python=sys.executable, root=str(self.root)))
            (binaries / name).chmod(0o755)
        for patch in (mock.patch.object(ci_cache, "STORE_DIR", str(self.store)), mock.patch.dict(os.environ, PATH=str(binaries))):
            patch.start()
            self.addCleanup(patch.stop)
        self.infos: dict[str, dict[str, Any]] = {}
        self.legacy = False

    def realise(self, name: str, content: str, **attributes: Any) -> None:
        (self.store / name).write_text(content)
        self.infos[name] = info(content, **attributes)

    def run_main(self, *derivations: dict[str, Any], arguments: tuple[str, ...] = ("target",)) -> tuple[int, str, str]:
        document = {"version": 4, "derivations": {f"{index}.drv": value for index, value in enumerate(derivations)}}
        state = {"derivations": document, "infos": self.infos, "legacy": self.legacy}
        (self.root / "state.json").write_text(json.dumps(state))
        (self.root / "calls").write_text("")
        output, errors = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            status = ci_cache.main(["--cache-dir", str(self.cache), *arguments])
        return status, output.getvalue(), errors.getvalue()

    def calls(self, program: str) -> list[list[str]]:
        calls = [json.loads(line) for line in (self.root / "calls").read_text().splitlines()]
        return [arguments for name, *arguments in calls if name == program]

    def test_mirrors_unsigned_outputs_and_skips_signed_and_unrealised_ones(self) -> None:
        self.realise(APP, "app", references=(SIGNED,))
        self.realise(SOURCE, "source", ca=SOURCE_CA)
        self.realise(SIGNED, "glibc", signatures=("cache.nixos.org-1:signature",))
        (self.store / OLD_APP).write_text("left behind by a failed build")
        for legacy in (False, True):
            with self.subTest(legacy=legacy):
                self.legacy = legacy
                shutil.rmtree(self.cache, ignore_errors=True)
                result = self.run_main(
                    derivation(out=APP, doc=APP_DOC), fixed_output_derivation(SOURCE), derivation(out=SIGNED), derivation(out=OLD_APP)
                )
                self.assertEqual(result, (0, "ci-cache: kept=0 added=2 pruned=0 total=2 size_mb=0.0\n", ""))
                self.assertEqual(
                    snapshot(self.cache),
                    {
                        "nix-cache-info": "StoreDir: /nix/store\nWantMassQuery: 1\nPriority: 10\n",
                        f"{'a' * 32}.narinfo": entry(APP, "app", (SIGNED,)).narinfo(),
                        f"{'c' * 32}.narinfo": entry(SOURCE, "source", ca=SOURCE_CA).narinfo(),
                        f"nar/{'a' * 32}.nar": "app",
                        f"nar/{'c' * 32}.nar": "source",
                    },
                )

    def test_keeps_cached_entries_without_dumping_them_again(self) -> None:
        self.realise(APP_DOC, "doc")
        self.realise(SOURCE, "source")
        self.run_main(derivation(doc=APP_DOC), fixed_output_derivation(SOURCE))
        before = snapshot(self.cache)
        (self.store / SOURCE).unlink()
        self.realise(APP, "app")
        status, output, _ = self.run_main(derivation(out=APP, doc=APP_DOC), fixed_output_derivation(SOURCE))
        self.assertEqual((status, output), (0, "ci-cache: kept=2 added=1 pruned=0 total=3 size_mb=0.0\n"))
        self.assertEqual(self.calls("nix-store"), [["--dump", f"{self.store}/{APP}"]])
        self.assertLessEqual(before.items(), snapshot(self.cache).items())

    def test_prunes_stale_entries_and_replaces_incomplete_ones(self) -> None:
        for name in (APP, APP_DOC, OLD_APP):
            self.realise(name, name)
        current = derivation(out=APP, doc=APP_DOC)
        self.run_main(current, derivation(out=OLD_APP))
        (self.cache / f"{'a' * 32}.narinfo").unlink()
        (self.cache / "nar" / f"{'b' * 32}.nar").unlink()
        (self.cache / "nar" / f"{'c' * 32}.nar.tmp").write_text("interrupted")
        (self.cache / f"{'f' * 32}.narinfo.tmp").write_text("interrupted")
        status, output, _ = self.run_main(current)
        self.assertEqual((status, output), (0, "ci-cache: kept=0 added=2 pruned=5 total=2 size_mb=0.0\n"))
        expected = {"nix-cache-info", *(f"{key * 32}.narinfo" for key in "ab"), *(f"nar/{key * 32}.nar" for key in "ab")}
        self.assertEqual(snapshot(self.cache).keys(), expected)

    def test_dry_run_reports_changes_without_writing_them(self) -> None:
        self.realise(APP, "a" * 1_500_000)
        self.realise(OLD_APP, "old")
        dry_run = ("--dry-run", "target")
        status, output, _ = self.run_main(derivation(out=APP), arguments=dry_run)
        self.assertEqual((status, output), (0, "ci-cache: dry-run kept=0 added=1 pruned=0 total=1 size_mb=1.5\n"))
        self.assertFalse(self.cache.exists())
        self.run_main(derivation(out=OLD_APP))
        before = snapshot(self.cache)
        status, output, _ = self.run_main(derivation(out=APP), arguments=dry_run)
        self.assertEqual((status, output), (0, "ci-cache: dry-run kept=0 added=1 pruned=1 total=1 size_mb=1.5\n"))
        self.assertEqual(self.calls("nix-store"), [])
        self.assertEqual(snapshot(self.cache), before)

    def test_queries_path_info_in_batches(self) -> None:
        for name in (APP, APP_DOC, SOURCE):
            self.realise(name, name)
        with mock.patch.object(ci_cache, "PATH_INFO_BATCH", 2):
            status, output, _ = self.run_main(derivation(out=APP, doc=APP_DOC, src=SOURCE))
        self.assertEqual((status, output), (0, "ci-cache: kept=0 added=3 pruned=0 total=3 size_mb=0.0\n"))
        batches = [arguments[4:] for arguments in self.calls("nix") if arguments[0] == "path-info"]
        self.assertEqual([[Path(path).name for path in batch] for batch in batches], [[APP, APP_DOC], [SOURCE]])

    def test_reads_targets_from_arguments_and_a_file(self) -> None:
        targets = self.root / "targets"
        targets.write_text("flake#b\nflake#c\n")
        self.run_main(arguments=("flake#a", "--targets-file", str(targets)))
        self.assertEqual(self.calls("nix"), [["derivation", "show", "--recursive", "flake#a", "flake#b", "flake#c"]])

    def test_rejects_an_empty_target_list(self) -> None:
        targets = self.root / "targets"
        targets.write_text("\n")
        with self.assertRaises(SystemExit) as raised:
            self.run_main(arguments=("--targets-file", str(targets)))
        self.assertEqual(raised.exception.code, 2)

    def test_publishes_nothing_when_a_dump_does_not_match(self) -> None:
        self.realise(APP, "app")
        for dumped in ("ap", "apq"):
            with self.subTest(dumped):
                (self.store / APP).write_text(dumped)
                status, _, errors = self.run_main(derivation(out=APP))
                expected = f"expected a 3-byte NAR with hash {nar_hash('app')}, dumped {len(dumped)} bytes that do not match"
                self.assertEqual((status, errors), (1, f"ci-cache: {self.store}/{APP}: {expected}\n"))
                self.assertEqual(snapshot(self.cache).keys(), {"nix-cache-info", f"nar/{'a' * 32}.nar.tmp"})

    def test_reports_a_failing_nix_command_and_leaves_the_cache_alone(self) -> None:
        self.realise(APP, "app")
        self.run_main(derivation(out=APP))
        before = snapshot(self.cache)
        status, _, errors = self.run_main(arguments=("missing",))
        self.assertEqual(status, 1)
        self.assertIn("nix derivation show exited with status 1: error: flake does not provide attribute 'missing'", errors)
        self.assertEqual(snapshot(self.cache), before)

    def test_init_creates_a_valid_cache_and_keeps_existing_entries(self) -> None:
        self.assertEqual(self.run_main(arguments=("--init",)), (0, "", ""))
        self.assertTrue((self.cache / "nar").is_dir())
        self.assertEqual(snapshot(self.cache), {"nix-cache-info": ci_cache.CACHE_INFO})
        self.realise(APP, "app")
        self.run_main(derivation(out=APP))
        before = snapshot(self.cache)
        self.assertEqual(self.run_main(arguments=("--init",)), (0, "", ""))
        self.assertEqual(snapshot(self.cache), before)

    def damage(self) -> dict[str, Callable[[], object]]:
        nar = self.cache / "nar" / f"{'a' * 32}.nar"
        narinfo = self.cache / f"{'a' * 32}.narinfo"
        text = entry(APP, "app").narinfo()

        def replace_with_link() -> None:
            nar.rename(self.root / "elsewhere")
            nar.symlink_to(self.root / "elsewhere")

        def empty_with_matching_size() -> None:
            nar.write_text("")
            narinfo.write_text(entry(APP, "").narinfo())

        return {
            "truncated NAR": lambda: nar.write_text("ap"),
            "NAR padded back to its size": lambda: nar.write_text("ap\0"),
            "oversized NAR": lambda: nar.write_text("app+"),
            "empty NAR": empty_with_matching_size,
            "linked NAR": replace_with_link,
            "missing NAR": nar.unlink,
            "missing narinfo": narinfo.unlink,
            "empty narinfo": lambda: narinfo.write_text(""),
            "truncated narinfo": lambda: narinfo.write_text(text[:-1]),
            "binary narinfo": lambda: narinfo.write_bytes(b"\xff\0"),
            "narinfo without NarSize": lambda: narinfo.write_text(text.replace("NarSize: 3\n", "")),
            "narinfo with a wrong NarSize": lambda: narinfo.write_text(text.replace("NarSize: 3", "NarSize: 4")),
            "narinfo with a wrong URL": lambda: narinfo.write_text(text.replace("URL: nar/a", "URL: nar/b")),
            "narinfo of another path": lambda: narinfo.write_text(entry(APP_DOC, "doc").narinfo()),
        }

    def fill_and_damage(self, damage: str) -> dict[str, str]:
        shutil.rmtree(self.cache, ignore_errors=True)
        for name, content in ((APP, "app"), (APP_DOC, "doc")):
            self.realise(name, content)
        self.run_main(derivation(out=APP, doc=APP_DOC))
        intact = snapshot(self.cache)
        self.damage()[damage]()
        self.assertNotEqual(snapshot(self.cache), intact)
        return intact

    def test_init_removes_each_kind_of_damaged_entry_and_keeps_the_rest(self) -> None:
        for damage in self.damage():
            with self.subTest(damage):
                intact = self.fill_and_damage(damage)
                self.assertEqual(self.run_main(arguments=("--init",)), (0, "ci-cache: init kept=1 pruned=1\n", ""))
                self.assertEqual(snapshot(self.cache), {path: text for path, text in intact.items() if "a" * 32 not in path})

    def test_init_removes_interrupted_writes_and_orphans(self) -> None:
        self.realise(APP, "app")
        self.run_main(derivation(out=APP))
        intact = snapshot(self.cache)
        (self.cache / "nar" / f"{'a' * 32}.nar.tmp").write_text("ap")
        (self.cache / f"{'b' * 32}.narinfo.tmp").write_text("StorePath")
        (self.cache / "nix-cache-info.tmp").write_text("StoreDir")
        (self.cache / "nar" / f"{'c' * 32}.nar").write_text("source")
        (self.cache / f"{'d' * 32}.narinfo").write_text(entry(OLD_APP, "old").narinfo())
        self.assertEqual(self.run_main(arguments=("--init",)), (0, "ci-cache: init kept=1 pruned=4\n", ""))
        self.assertEqual(snapshot(self.cache), intact)

    def test_dry_run_never_counts_a_damaged_entry_as_kept(self) -> None:
        for damage in self.damage():
            with self.subTest(damage):
                self.fill_and_damage(damage)
                before = snapshot(self.cache)
                status, output, _ = self.run_main(derivation(out=APP, doc=APP_DOC), arguments=("--dry-run", "target"))
                self.assertEqual((status, output), (0, "ci-cache: dry-run kept=1 added=1 pruned=1 total=2 size_mb=0.0\n"))
                self.assertEqual(self.calls("nix-store"), [])
                self.assertEqual(snapshot(self.cache), before)

    def test_replaces_a_damaged_entry(self) -> None:
        for damage in self.damage():
            with self.subTest(damage):
                intact = self.fill_and_damage(damage)
                status, output, _ = self.run_main(derivation(out=APP, doc=APP_DOC))
                self.assertEqual((status, output), (0, "ci-cache: kept=1 added=1 pruned=1 total=2 size_mb=0.0\n"))
                self.assertEqual(self.calls("nix-store"), [["--dump", f"{self.store}/{APP}"]])
                self.assertEqual(snapshot(self.cache), intact)

    def test_prunes_a_damaged_entry_that_the_build_did_not_need(self) -> None:
        for damage in self.damage():
            with self.subTest(damage):
                intact = self.fill_and_damage(damage)
                (self.store / APP).unlink()
                status, output, _ = self.run_main(derivation(out=APP, doc=APP_DOC))
                self.assertEqual((status, output), (0, "ci-cache: kept=1 added=0 pruned=1 total=1 size_mb=0.0\n"))
                self.assertEqual(snapshot(self.cache), {path: text for path, text in intact.items() if "a" * 32 not in path})


@unittest.skipUnless(shutil.which("nix"), "needs Nix, which the build sandbox and the lint job lack")
class NixRoundtripTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.cache = self.root / "cache"
        self.application = self.run_nix("nix-instantiate", "--expr", ROUNDTRIP)
        self.output = self.run_nix("nix-store", "--realise", self.application)
        self.library = Path(self.output).read_text().strip()
        self.fixed = Path(self.library).read_text().strip()
        self.assertIn("kept=0 added=3 pruned=0 total=3", self.run_main(self.application))

    def run_nix(self, *command: str) -> str:
        completed = subprocess.run(command, capture_output=True, text=True)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        return completed.stdout.strip()

    def run_main(self, *arguments: str) -> str:
        output, errors = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(errors):
            status = ci_cache.main(["--cache-dir", str(self.cache), *arguments])
        self.assertEqual(status, 0, errors.getvalue())
        return output.getvalue()

    def substitute(self, path: str, *expected: str) -> None:
        with tempfile.TemporaryDirectory(dir=self.root) as store:
            options = ["--option", "substituters", f"file://{self.cache}?trusted=1&priority=10", "--option", "max-jobs", "0"]
            self.run_nix("nix-store", "--store", store, "--realise", path, *options)
            for substituted in (path, *expected):
                self.assertEqual(Path(f"{store}{substituted}").read_text(), Path(substituted).read_text())

    def test_nix_substitutes_the_whole_closure_without_building(self) -> None:
        self.substitute(self.output, self.library, self.fixed)

    def test_nix_substitutes_from_a_repaired_cache(self) -> None:
        nar = ci_cache.nar_path(self.cache, ci_cache.digest(ci_cache.store_name(self.library)))
        content = nar.read_bytes()
        half = content[: len(content) // 2]
        for name, damaged in (("truncated", half), ("padded", half.ljust(len(content), b"\0"))):
            with self.subTest(name):
                nar.write_bytes(damaged)
                with self.assertRaises(AssertionError):
                    self.substitute(self.output)
                self.assertEqual(self.run_main("--init"), "ci-cache: init kept=2 pruned=1\n")
                self.substitute(self.fixed)
                self.assertIn("kept=2 added=1 pruned=0 total=3", self.run_main(self.application))
                self.substitute(self.output, self.library, self.fixed)


if __name__ == "__main__":
    unittest.main()
