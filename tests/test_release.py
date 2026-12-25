from __future__ import annotations

import contextlib
from datetime import date
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "pkgs/update"))
import release

DAY = date(2026, 12, 26)
INTRO = "# Changelog\n\nIntro.\n\n"
RELEASED = "## 0.3.0 - 2026-12-25\n\n### Added\n\n- Third.\n\n## 0.2.0 - 2026-12-24\n\n- Second.\n"
TAGS = ("v0.1.0", "v0.3.0", "v0.2.0")
OLD_BLOOD = release.BloodPin("0.0.22", "0.0.20")
NEW_BLOOD = release.BloodPin("0.0.23", "0.0.20")
NEW_FLOOR = release.BloodPin("0.0.23", "0.0.23")
NEW_ENTRY = "- The default release is Blood `v0.0.23`."
FLOOR_SENTENCE = " It raises Blood's security floor from `v0.0.20` to `v0.0.23`, so a project that pins an older release must upgrade or set `allowOldToolchain = true`."
BOT = "bot@example.com"


def changelog(unreleased: str = "") -> str:
    body = f"{unreleased}\n\n" if unreleased else ""
    return f"{INTRO}## Unreleased\n\n{body}{RELEASED}"


def dated(notes: str, version: str = "0.4.0", day: str = "2026-12-26") -> str:
    return f"{INTRO}## Unreleased\n\n## {version} - {day}\n\n{notes}\n\n{RELEASED}"


class ParseChangelogTest(unittest.TestCase):
    def test_reads_the_unreleased_changes_and_every_release(self) -> None:
        parsed = release.parse_changelog(changelog("### Fixed\n\n- A bug."))
        self.assertEqual(parsed.preamble, INTRO)
        self.assertEqual(parsed.unreleased, "### Fixed\n\n- A bug.")
        self.assertEqual(parsed.released, RELEASED)
        self.assertEqual(parsed.releases, (release.Release("0.3.0", "### Added\n\n- Third."), release.Release("0.2.0", "- Second.")))

    def test_the_unreleased_section_is_optional(self) -> None:
        parsed = release.parse_changelog(INTRO + RELEASED)
        self.assertEqual((parsed.unreleased, parsed.releases[0].version), ("", "0.3.0"))

    def test_rejects_headings_that_would_never_be_released(self) -> None:
        for heading in ("0.3.1", "[0.3.1] - 2026-12-26", "v0.3.1 - 2026-12-26", "0.3.1 – 2026-12-26", "0.03.1 - 2026-12-26", "0.3.1-rc.1 - 2026-12-26", "Unreleased"):
            with self.subTest(heading), self.assertRaisesRegex(release.ReleaseError, "belongs"):
                release.parse_changelog(f"{INTRO}## Unreleased\n\n## {heading}\n\n- Fix.\n\n{RELEASED}")

    def test_rejects_other_unusable_releases(self) -> None:
        for text, message in (
            (INTRO, "no dated release"),
            (f"## 0.3.1 - 2026-02-30\n\n- Fix.\n\n{RELEASED}", "dates 0.3.1 2026-02-30"),
            (f"## 0.3.1 - 2026-12-26\n\n{RELEASED}", "no notes for 0.3.1"),
            (f"## 0.2.9 - 2026-12-26\n\n- Fix.\n\n{RELEASED}", "newest first"),
            (f"## 0.3.0 - 2026-12-26\n\n- Fix.\n\n{RELEASED}", "newest first"),
        ):
            with self.subTest(message), self.assertRaisesRegex(release.ReleaseError, message):
                release.parse_changelog(text)

    def test_reads_this_repository(self) -> None:
        release.parse_changelog((ROOT / "CHANGELOG.md").read_text(encoding="utf-8"))


class LatestVersionTest(unittest.TestCase):
    def test_orders_versions_and_ignores_other_tags(self) -> None:
        self.assertEqual(release.latest_version(["v0.9.0", "v0.10.0", "v0.10.0-rc.1", "v1", "nightly", "0.11.0", "vendor-v0.12.0"]), "0.10.0")

    def test_refuses_a_checkout_without_release_tags(self) -> None:
        with self.assertRaisesRegex(release.ReleaseError, "fetch the tags first"):
            release.latest_version(["nightly"])


class ProposeReleaseTest(unittest.TestCase):
    def propose(self, unreleased: str, current: release.BloodPin = NEW_BLOOD) -> str | None:
        proposal = release.propose_release(changelog(unreleased), TAGS, OLD_BLOOD, current, DAY)
        return proposal and proposal.changelog

    def test_dates_the_unreleased_changes_without_repeating_an_entry(self) -> None:
        for entry in (NEW_ENTRY, f"{NEW_ENTRY} It is faster."):
            for current in (NEW_BLOOD, NEW_FLOOR):
                notes = f"### Added\n\n- A feature.\n\n### Changed\n\n- Something.\n{entry}\n\n### Fixed\n\n- A bug."
                with self.subTest(entry=entry, current=current):
                    self.assertEqual(self.propose(notes, current), dated(notes))

    def test_writes_the_entry_when_nothing_else_changed(self) -> None:
        self.assertEqual(self.propose(""), dated(f"### Changed\n\n{NEW_ENTRY}"))

    def test_warns_about_a_raised_security_floor(self) -> None:
        self.assertEqual(self.propose("", NEW_FLOOR), dated(f"### Changed\n\n{NEW_ENTRY}{FLOOR_SENTENCE}"))

    def test_adds_a_missing_entry_to_the_other_changes(self) -> None:
        for before, after in (
            ("### Changed\n\n- Something.", f"### Changed\n\n{NEW_ENTRY}\n- Something."),
            ("### Fixed\n\n- A bug.\n\n### Changed\n- Something.", f"### Fixed\n\n- A bug.\n\n### Changed\n\n{NEW_ENTRY}\n- Something."),
            ("### Changed\n\n### Fixed\n\n- A bug.", f"### Changed\n\n{NEW_ENTRY}\n\n### Fixed\n\n- A bug."),
            ("### Added\n\n- New.\n\n### Fixed\n\n- A bug.", f"### Added\n\n- New.\n\n### Changed\n\n{NEW_ENTRY}\n\n### Fixed\n\n- A bug."),
            ("### Added\n\n- Works with `v0.0.23`.", f"### Added\n\n- Works with `v0.0.23`.\n\n### Changed\n\n{NEW_ENTRY}"),
            ("- No heading.", f"- No heading.\n\n### Changed\n\n{NEW_ENTRY}"),
        ):
            with self.subTest(before):
                self.assertEqual(self.propose(before), dated(after))

    def test_corrects_an_entry_that_names_a_superseded_release(self) -> None:
        superseded = "- The default release is Blood `v0.0.22`. It raises Blood's security floor from `v0.0.19` to `v0.0.20`, so a project that pins an older release must upgrade or set `allowOldToolchain = true`."
        for before in ("- The default release is Blood `v0.0.22`.", superseded):
            with self.subTest(before):
                notes = self.propose(f"### Changed\n\n- First.\n{before} It is faster.\n- Last.", NEW_FLOOR)
                self.assertEqual(notes, dated(f"### Changed\n\n- First.\n{NEW_ENTRY}{FLOOR_SENTENCE} It is faster.\n- Last."))

    def test_proposes_nothing_without_a_newer_default(self) -> None:
        for current in (OLD_BLOOD, release.BloodPin("0.0.9", "0.0.9")):
            with self.subTest(current):
                self.assertIsNone(self.propose("### Fixed\n\n- A bug.", current))

    def test_proposes_nothing_while_a_dated_release_waits_for_its_tag(self) -> None:
        for version in ("0.3.1", "0.4.0"):
            with self.subTest(version):
                self.assertIsNone(release.propose_release(dated("- Fix.", version), TAGS, OLD_BLOOD, NEW_BLOOD, DAY))

    def test_raises_the_minor_version(self) -> None:
        for latest, expected in (("0.3.0", "0.4.0"), ("0.9.4", "0.10.0"), ("1.2.3", "1.3.0")):
            with self.subTest(latest):
                proposal = release.propose_release(changelog(), [f"v{latest}"], OLD_BLOOD, NEW_BLOOD, DAY)
                self.assertEqual(proposal and proposal.version, expected)

    def test_a_merged_proposal_is_tagged_once(self) -> None:
        proposed = self.propose("### Fixed\n\n- A bug.") or ""
        plan = release.plan_tag(proposed, TAGS, NEW_BLOOD)
        self.assertEqual(plan, {"should_tag": True, "tag": "v0.4.0", "notes": f"### Changed\n\n{NEW_ENTRY}\n\n### Fixed\n\n- A bug."})
        self.assertFalse(release.plan_tag(proposed, [*TAGS, "v0.4.0"], NEW_BLOOD)["should_tag"])
        self.assertIsNone(release.propose_release(proposed, [*TAGS, "v0.4.0"], NEW_BLOOD, NEW_BLOOD, DAY))


class PlanTagTest(unittest.TestCase):
    def test_tags_a_patch_release(self) -> None:
        for text in (dated("- Fix.", "0.3.1"), dated("- Fix.", "0.3.1").replace("## Unreleased\n\n", "")):
            with self.subTest(text):
                self.assertEqual(release.plan_tag(text, TAGS, OLD_BLOOD), {"should_tag": True, "tag": "v0.3.1", "notes": "- Fix."})

    def test_never_moves_a_tag(self) -> None:
        plan = {"should_tag": False, "tag": "v0.3.0", "notes": "### Added\n\n- Third."}
        for tags in (TAGS, (*TAGS, "v0.4.0")):
            with self.subTest(tags):
                self.assertEqual(release.plan_tag(changelog("- Next."), tags, NEW_BLOOD), plan)

    def test_never_tags_an_older_release(self) -> None:
        for newer in ("v0.4.0", "v0.10.0", "v0.3.2-rc.1"):
            with self.subTest(newer), self.assertRaisesRegex(release.ReleaseError, f"starts at 0.3.1, but {newer} is already tagged"):
                release.plan_tag(dated("- Fix.", "0.3.1"), (*TAGS, newer), OLD_BLOOD)

    def test_refuses_notes_that_name_another_default(self) -> None:
        text = dated("### Changed\n\n- The default release is Blood `v0.0.22`.")
        with self.assertRaisesRegex(release.ReleaseError, "says that 0.4.0 has Blood v0.0.22, but pkgs/releases.json has v0.0.23"):
            release.plan_tag(text, TAGS, NEW_BLOOD)
        self.assertFalse(release.plan_tag(text, (*TAGS, "v0.4.0"), NEW_BLOOD)["should_tag"])


class CommandTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(directory.name)
        identity = {"GIT_AUTHOR_NAME": "A", "GIT_AUTHOR_EMAIL": "a@example.com", "GIT_COMMITTER_NAME": "A", "GIT_COMMITTER_EMAIL": "a@example.com"}
        isolation = {"GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
        environment = mock.patch.dict(os.environ, {**identity, **isolation})
        environment.start()
        self.addCleanup(environment.stop)
        self.git("init", "--quiet", "--initial-branch=main")
        release.PIN.parent.mkdir()
        self.initial_release = self.commit(changelog(), OLD_BLOOD)
        self.git("tag", "--annotate", "v0.3.0", "--message", "v0.3.0")
        self.commit(changelog("### Fixed\n\n- A bug."), NEW_BLOOD)

    def git(self, *arguments: str) -> str:
        return subprocess.run(["git", *arguments], check=True, capture_output=True, text=True).stdout.strip()

    def commit(self, text: str, blood: release.BloodPin, email: str = "a@example.com") -> str:
        release.CHANGELOG.write_text(text, encoding="utf-8")
        release.PIN.write_text(json.dumps({"default": blood.default, "oldestPin": blood.oldest}), encoding="utf-8")
        self.git("add", "--all")
        with mock.patch.dict(os.environ, {"GIT_COMMITTER_EMAIL": email}):
            self.git("commit", "--quiet", "--message", "change")
        return self.git("rev-parse", "HEAD")

    def run_command(self, *arguments: str) -> tuple[int, dict[str, object], str]:
        with contextlib.redirect_stdout(io.StringIO()) as output, contextlib.redirect_stderr(io.StringIO()) as errors:
            status = release.main(list(arguments))
        return status, json.loads(output.getvalue() or "{}"), errors.getvalue()

    def prepare(self, *arguments: str) -> str:
        before = release.CHANGELOG.read_text(encoding="utf-8")
        status, plan, errors = self.run_command("prepare", "--committer-email", BOT, *arguments)
        self.assertEqual((status, errors), (0, ""))
        self.assertEqual(release.CHANGELOG.read_text(encoding="utf-8") != before, plan["action"] == "update")
        return str(plan["action"])

    def open_pull_request(self, day: str | None = None) -> None:
        self.assertEqual(self.prepare(), "update")
        text = release.CHANGELOG.read_text(encoding="utf-8")
        if day:
            text = release.RELEASE_HEADING.sub(rf"\1 - {day}", text, count=1)
        self.git("switch", "--quiet", "--create", "release/prepare")
        self.commit(text, NEW_BLOOD, BOT)
        self.git("switch", "--quiet", "main")

    def test_dates_the_changelog_for_a_new_default(self) -> None:
        status, plan, _ = self.run_command("prepare", "--committer-email", BOT)
        self.assertEqual(status, 0)
        message = "v0.4.0 moves the default release from Blood v0.0.22 to v0.0.23"
        self.assertEqual(plan, {"action": "update", "tag": "v0.4.0", "message": message})
        newest = release.parse_changelog(release.CHANGELOG.read_text(encoding="utf-8")).releases[0]
        self.assertEqual(newest, release.Release("0.4.0", f"### Changed\n\n{NEW_ENTRY}\n\n### Fixed\n\n- A bug."))

    def test_does_nothing_once_the_release_is_dated_or_tagged(self) -> None:
        self.commit(dated("- Fix."), NEW_BLOOD)
        self.assertEqual(self.prepare(), "none")
        self.git("tag", "v0.4.0")
        self.assertEqual(self.prepare(), "none")

    def test_waits_for_the_pins_on_main_to_be_verified(self) -> None:
        verified = self.git("rev-parse", "HEAD")
        self.commit(changelog("### Fixed\n\n- Another bug."), NEW_BLOOD)
        self.assertEqual(self.prepare("--verified", verified), "update")
        self.git("restore", ".")
        self.commit(changelog(), release.BloodPin("0.0.24", "0.0.20"))
        self.assertEqual(self.prepare("--verified", verified), "none")
        status, _, errors = self.run_command("prepare", "--committer-email", BOT, "--verified", "f" * 40)
        self.assertEqual(status, 1)
        self.assertIn("rev-parse", errors)

    def test_keeps_a_pull_request_from_an_earlier_day(self) -> None:
        self.open_pull_request("2020-01-01")
        self.assertEqual(self.prepare("--branch", "release/prepare"), "keep")

    def test_updates_a_pull_request_that_main_has_outgrown(self) -> None:
        self.open_pull_request()
        self.commit(changelog("### Fixed\n\n- Another bug."), NEW_BLOOD)
        self.assertEqual(self.prepare("--branch", "release/prepare"), "update")

    def test_leaves_manual_edits_alone(self) -> None:
        self.open_pull_request()
        self.commit(changelog("### Fixed\n\n- Another bug."), NEW_BLOOD)
        generated = self.git("rev-parse", "release/prepare")
        for case, arguments in (
            ("another commit", ("commit", "--quiet", "--allow-empty", "--message", "reword")),
            ("amended commit", ("commit", "--quiet", "--amend", "--message", "reword")),
        ):
            with self.subTest(case):
                self.git("switch", "--quiet", "--force-create", "release/prepare", generated)
                self.git(*arguments)
                self.git("switch", "--quiet", "main")
                self.assertEqual(self.prepare("--branch", "release/prepare"), "leave")
        with self.subTest("another file"):
            self.git("switch", "--quiet", "--force-create", "release/prepare", generated)
            Path("README.md").write_text("Edited.\n", encoding="utf-8")
            self.git("add", "README.md")
            with mock.patch.dict(os.environ, {"GIT_COMMITTER_EMAIL": BOT}):
                self.git("commit", "--quiet", "--amend", "--no-edit")
            self.git("switch", "--quiet", "main")
            self.assertEqual(self.prepare("--branch", "release/prepare"), "leave")

    def test_plans_the_tag(self) -> None:
        self.assertEqual(
            self.run_command("tag"),
            (0, {"should_tag": False, "tag": "v0.3.0", "commit": self.initial_release, "notes": "### Added\n\n- Third."}, ""),
        )
        release_commit = self.commit(dated("- Fix.", "0.3.1"), NEW_BLOOD)
        self.assertEqual(
            self.run_command("tag"),
            (0, {"should_tag": True, "tag": "v0.3.1", "commit": release_commit, "notes": "- Fix."}, ""),
        )

    def test_retry_tags_the_release_commit_after_later_commits(self) -> None:
        notes = f"### Changed\n\n{NEW_ENTRY}"
        release_commit = self.commit(dated(notes, "0.4.0"), NEW_BLOOD)
        self.commit(dated(notes, "0.4.0").replace("## Unreleased\n\n", "## Unreleased\n\n### Added\n\n- Later.\n\n"), release.BloodPin("0.0.24", "0.0.20"))
        self.assertEqual(
            self.run_command("tag"),
            (0, {"should_tag": True, "tag": "v0.4.0", "commit": release_commit, "notes": notes}, ""),
        )

    def test_retry_validates_the_release_commit_pins_and_notes(self) -> None:
        bad_notes = "### Changed\n\n- The default release is Blood `v0.0.22`."
        self.commit(dated(bad_notes, "0.4.0"), NEW_BLOOD)
        self.commit(dated(bad_notes, "0.4.0"), OLD_BLOOD)
        status, plan, errors = self.run_command("tag")
        self.assertEqual((status, plan), (1, {}))
        self.assertIn("says that 0.4.0 has Blood v0.0.22, but pkgs/releases.json has v0.0.23", errors)

    def test_reads_recovery_notes_from_the_existing_tag(self) -> None:
        release_commit = self.commit(dated("- Original.", "0.3.1"), NEW_BLOOD)
        self.git("tag", "--annotate", "v0.3.1", "--message", "v0.3.1")
        self.commit(dated("- Edited later.", "0.3.1"), NEW_BLOOD)
        self.assertEqual(
            self.run_command("tag"),
            (0, {"should_tag": False, "tag": "v0.3.1", "commit": release_commit, "notes": "- Original."}, ""),
        )

    def test_fails_loudly_without_tags(self) -> None:
        self.git("tag", "--delete", "v0.3.0")
        for arguments in (("tag",), ("prepare", "--committer-email", BOT)):
            with self.subTest(arguments):
                status, plan, errors = self.run_command(*arguments)
                self.assertEqual((status, plan), (1, {}))
                self.assertIn("release: this checkout has no release tag", errors)


if __name__ == "__main__":
    unittest.main()
