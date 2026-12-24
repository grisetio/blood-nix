from __future__ import annotations

import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "checks"))
import verify_source

VERSION = "1.2.3"
SEED_VERSION = "1.2.2"
COMMIT = "a" * 40
RECEIPT = {"route": "query-v2", "ok": True, "peak_rss_bytes": 1024}
PROFILE = {"profile": 1, "mode": "on", "peak_rss_bytes": 3 * 2**30, "stages": [{"stage": "check", "total_ns": 1_500_000_000}]}
STAGES = ("stage1", "stage2", "stage3", "official-rebuild")

FAKE_COMPILER = """#!{python} -ISB
import json, os, shutil, sys
from pathlib import Path
if sys.argv[1:] == ["--version"]:
    print({banner!r})
    raise SystemExit
db, output = Path(sys.argv[2]), Path(sys.argv[-1])
home, temporary = Path(os.environ["HOME"]), Path(os.environ["TMPDIR"])
with open({log!r}, "a") as log:
    fresh = not db.exists() and not any(home.iterdir()) and not any(temporary.iterdir())
    log.write(json.dumps(dict(compiler={name!r}, arguments=sys.argv[1:], cwd=os.getcwd(), db=str(db), home=str(home), tmp=str(temporary), fresh=fresh)) + "\\n")
db.mkdir()
(db / "store").write_text("used")
if {product!r}:
    shutil.copy({product!r}, output)
print({receipt!r})
print("query files=1", {profile!r}, sep="\\n", file=sys.stderr)
raise SystemExit({status!r})
"""


class VerifySourceTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        self.log = self.root / "log"
        self.workspace = self.root / "workspace"
        self.workspace.mkdir()
        c_compiler = self.root / "clang"
        c_compiler.write_text("#!/bin/sh\necho 'clang version 99'\necho 'Target: any'\n")
        c_compiler.chmod(0o755)
        environment = mock.patch.dict(os.environ, {"BLOOD_CC": str(c_compiler)})
        environment.start()
        self.addCleanup(environment.stop)
        self.compiler("other", builds="fixpoint")
        self.compiler("fixpoint", builds="fixpoint")
        self.compiler("bridge", builds="fixpoint")
        self.compiler("seed", builds="bridge", version=SEED_VERSION)
        self.compiler("official", builds="fixpoint")

    def compiler(
        self,
        name: str,
        *,
        builds: str | None,
        version: str = VERSION,
        receipt: object = RECEIPT,
        profile: object = PROFILE,
        status: int = 0,
    ) -> None:
        path = self.root / name
        path.write_text(
            FAKE_COMPILER.format(
                python=sys.executable,
                name=name,
                banner=f"blood {version} (#0, store vintage #0)",
                log=str(self.log),
                product=str(self.root / builds) if builds else "",
                receipt=receipt if isinstance(receipt, str) else json.dumps(receipt),
                profile=json.dumps(profile),
                status=status,
            )
        )
        path.chmod(0o755)

    def verify(self) -> tuple[int, str]:
        output = io.StringIO()
        arguments = {
            "version": VERSION,
            "commit": COMMIT,
            "system": "x86_64-linux",
            "seed-version": SEED_VERSION,
            "seed": self.root / "seed",
            "released-seed": self.root / "bridge",
            "official": self.root / "official",
            "released-official": self.root / "other",
            "workspace": self.workspace,
            "work": self.root / "stages",
            "out": self.root / "out",
        }
        argv = [part for name, value in arguments.items() for part in (f"--{name}", str(value))]
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            status = verify_source.main(argv)
        return status, output.getvalue()

    def assert_refused(self, message: str) -> None:
        status, output = self.verify()
        self.assertEqual(status, 1, output)
        self.assertIn(message, output)
        self.assertFalse((self.root / "out").exists())

    def sha256(self, name: str) -> str:
        return hashlib.sha256((self.root / name).read_bytes()).hexdigest()

    def test_reports_a_reproducible_release(self) -> None:
        status, output = self.verify()
        self.assertEqual(status, 0, output)
        self.assertEqual({path.name for path in (self.root / "out").iterdir()}, {"report.json", "summary.md"})
        report = json.loads((self.root / "out/report.json").read_text())
        self.assertIs(report["stage2MatchesStage3"], True)
        self.assertIs(report["stage2MatchesOfficialRebuild"], True)
        self.assertEqual((report["version"], report["commit"], report["system"]), (VERSION, COMMIT, "x86_64-linux"))
        self.assertEqual(report["cCompiler"], "clang version 99")
        self.assertEqual(report["seed"], {"version": SEED_VERSION, "releasedSha256": self.sha256("bridge"), "runSha256": self.sha256("seed")})
        self.assertEqual(report["official"], {"version": VERSION, "releasedSha256": self.sha256("other"), "runSha256": self.sha256("official")})
        self.assertEqual(tuple(report["stages"]), STAGES)
        self.assertEqual([stage["builtBy"] for stage in report["stages"].values()], ["seed", "stage1", "stage2", "official"])
        self.assertEqual([stage["sha256"] for stage in report["stages"].values()], [self.sha256("bridge")] + [self.sha256("fixpoint")] * 3)
        self.assertEqual({stage["peakRssBytes"] for stage in report["stages"].values()}, {3 * 2**30})
        self.assertEqual(report["stages"]["stage1"]["phaseSeconds"], {"check": 1.5})
        summary = (self.root / "out/summary.md").read_text()
        self.assertIn(summary, output)
        self.assertEqual(summary.count(": byte-identical\n"), 2)
        self.assertEqual(summary.count(self.sha256("fixpoint")), 3)
        self.assertIn("3.00 GiB", summary)

    def test_isolates_every_stage_and_deletes_its_store(self) -> None:
        self.verify()
        builds = [json.loads(line) for line in self.log.read_text().splitlines()]
        self.assertEqual([build["compiler"] for build in builds], ["seed", "bridge", "fixpoint", "official"])
        for build in builds:
            self.assertTrue(build["fresh"])
            self.assertEqual(build["cwd"], str(self.workspace))
            self.assertEqual(build["arguments"][2:6], ["--json", "--self-profile-json", "build", "blood.drive.main"])
            for directory in ("db", "home", "tmp"):
                self.assertFalse(Path(build[directory]).exists())
        for directory in ("db", "home", "tmp"):
            self.assertEqual(len({build[directory] for build in builds}), len(STAGES))

    def test_refuses_a_source_that_is_not_a_fixpoint(self) -> None:
        self.compiler("bridge", builds="other")
        self.compiler("official", builds="other")
        self.assert_refused("stage2 and stage3 differ")

    def test_refuses_an_official_binary_that_builds_something_else(self) -> None:
        self.compiler("official", builds="other")
        self.assert_refused("stage2 and official-rebuild differ")

    def test_refuses_compilers_that_report_another_version(self) -> None:
        for name, builds in (("seed", "bridge"), ("bridge", "fixpoint"), ("official", "fixpoint")):
            with self.subTest(name):
                self.setUp()
                self.compiler(name, builds=builds, version=f"{VERSION}0")
                self.assert_refused(f"reports 'blood {VERSION}0 ")

    def test_refuses_receipts_that_do_not_prove_a_build(self) -> None:
        for receipt in ("", "[]", {**RECEIPT, "ok": False}, {**RECEIPT, "route": "legacy"}, {"route": "query-v2"}):
            with self.subTest(receipt=receipt):
                self.setUp()
                self.compiler("seed", builds="bridge", version=SEED_VERSION, receipt=receipt)
                self.assert_refused("receipt")

    def test_shows_the_log_of_a_failed_build(self) -> None:
        self.compiler("seed", builds="bridge", version=SEED_VERSION, receipt="the diagnostic", status=3)
        self.assert_refused("the diagnostic")

    def test_refuses_a_build_without_an_executable(self) -> None:
        self.compiler("seed", builds=None, version=SEED_VERSION)
        self.assert_refused("wrote no executable for stage1")

    def test_metrics_are_optional(self) -> None:
        for profile in ({}, [], {**PROFILE, "peak_rss_bytes": "many", "stages": [{"stage": "check"}, 1]}, {**PROFILE, "stages": None}):
            with self.subTest(profile=profile):
                self.setUp()
                self.compiler("seed", builds="bridge", version=SEED_VERSION, receipt={"route": "query-v2", "ok": True}, profile=profile)
                status, output = self.verify()
                self.assertEqual(status, 0, output)


if __name__ == "__main__":
    unittest.main()
