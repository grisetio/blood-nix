from __future__ import annotations

import contextlib
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "checks"))
import source_check_plan

BOTH = {"x86_64-linux": "sha256-a", "aarch64-linux": "sha256-b"}
X86_ONLY = {"x86_64-linux": "sha256-a"}


def pins(default: str, seeds: dict[str, dict[str, str] | None]) -> dict[str, object]:
    return {
        "default": default,
        "releases": {
            version: {} if hashes is None else {"seed": {"version": "0.0.1", "hashes": hashes}}
            for version, hashes in seeds.items()
        },
    }


class SourceCheckPlanTest(unittest.TestCase):
    def assert_refused(self, releases: dict[str, object], system: str, requested: str) -> None:
        with self.assertRaises(source_check_plan.PlanError):
            source_check_plan.skip_notice(releases, system, requested)

    def test_runs_every_release_with_a_seed(self) -> None:
        releases = pins("1.0.10", {"1.0.9": BOTH, "1.0.10": BOTH})
        for requested in ("", "1.0.10", "v1.0.9"):
            with self.subTest(requested=requested):
                self.assertIsNone(source_check_plan.skip_notice(releases, "aarch64-linux", requested))

    def test_skips_a_requested_release_older_than_the_first_seed(self) -> None:
        releases = pins("1.0.10", {"1.0.8": X86_ONLY, "1.0.9": BOTH, "1.0.10": BOTH})
        notice = source_check_plan.skip_notice(releases, "aarch64-linux", "v1.0.8")
        self.assertIn("Skipped Blood 1.0.8 on aarch64-linux", notice or "")
        self.assertIn("before Blood 1.0.9", notice or "")
        self.assertIsNone(source_check_plan.skip_notice(releases, "x86_64-linux", "v1.0.8"))

    def test_refuses_a_default_release_without_a_seed(self) -> None:
        for seeds in ({"1.0.9": BOTH, "1.0.10": X86_ONLY}, {"1.0.9": BOTH, "1.0.10": None}, {"1.0.10": X86_ONLY}):
            for requested in ("", "1.0.10"):
                with self.subTest(seeds=seeds, requested=requested):
                    self.assert_refused(pins("1.0.10", seeds), "aarch64-linux", requested)
        self.assert_refused(pins("1.0.8", {"1.0.8": X86_ONLY, "1.0.9": BOTH}), "aarch64-linux", "")

    def test_refuses_a_requested_release_that_lost_its_seed(self) -> None:
        releases = pins("1.0.11", {"1.0.9": BOTH, "1.0.10": X86_ONLY, "1.0.11": BOTH})
        self.assert_refused(releases, "aarch64-linux", "1.0.10")

    def test_refuses_a_release_that_is_not_pinned(self) -> None:
        self.assert_refused(pins("1.0.10", {"1.0.10": BOTH}), "x86_64-linux", "9.9.9")

    def test_command_skips_only_what_upstream_never_seeded(self) -> None:
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(ROOT)
        for system, version, skipped in (
            ("aarch64-linux", "0.0.21", True),
            ("aarch64-linux", "0.0.22", False),
            ("x86_64-linux", "0.0.21", False),
        ):
            with self.subTest(system=system, version=version), contextlib.redirect_stdout(io.StringIO()) as output:
                self.assertEqual(source_check_plan.main(["--system", system, "--version", version]), 0)
                self.assertEqual(bool(output.getvalue()), skipped)

    def test_command_fails_loudly_without_a_notice(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(directory.name)
        source_check_plan.PINS.parent.mkdir()
        source_check_plan.PINS.write_text(json.dumps(pins("1.0.10", {"1.0.10": X86_ONLY})), encoding="utf-8")
        with contextlib.redirect_stdout(io.StringIO()) as output, contextlib.redirect_stderr(io.StringIO()) as errors:
            self.assertEqual(source_check_plan.main(["--system", "aarch64-linux", "--version", ""]), 1)
        self.assertEqual(output.getvalue(), "")
        self.assertIn("should pin a seed compiler for aarch64-linux", errors.getvalue())


if __name__ == "__main__":
    unittest.main()
