from __future__ import annotations

import argparse
from collections.abc import Iterable
from datetime import date, datetime, timezone
import json
from pathlib import Path
import re
import sys
from typing import NamedTuple

sys.path.append(str(Path(__file__).resolve().parent))
from bump import PIN, VERSION, BumpError, run, version_order

CHANGELOG = Path("CHANGELOG.md")
HEADING = re.compile(r"^## (.*)$", re.MULTILINE)
CHANGE_GROUP = re.compile(r"^(?=### )", re.MULTILINE)
RELEASE_HEADING = re.compile(r"((?:0|[1-9]\d*)(?:\.(?:0|[1-9]\d*)){2}) - (\d{4}-\d{2}-\d{2})", re.ASCII)
RELEASE_TAG = re.compile(f"v({VERSION.pattern})", re.ASCII)
DEFAULT_SENTENCE = "- The default release is Blood `v{}`."
FLOOR_SENTENCE = " It raises Blood's security floor from `v{}` to `v{}`, so a project that pins an older release must upgrade or set `allowOldToolchain = true`."


def sentence_pattern(sentence: str) -> str:
    return re.escape(sentence).replace(re.escape("{}"), f"({VERSION.pattern})")


DEFAULT_ENTRY = re.compile(f"^{sentence_pattern(DEFAULT_SENTENCE)}(?:{sentence_pattern(FLOOR_SENTENCE)})?", re.MULTILINE | re.ASCII)


class ReleaseError(Exception):
    pass


class BloodPin(NamedTuple):
    default: str
    oldest: str


class Release(NamedTuple):
    version: str
    notes: str


class Changelog(NamedTuple):
    preamble: str
    unreleased: str
    released: str
    releases: tuple[Release, ...]


class Proposal(NamedTuple):
    version: str
    changelog: str


def parse_blood_pin(text: str) -> BloodPin:
    pins = json.loads(text)
    return BloodPin(pins["default"], pins["oldestPin"])


def parse_release(title: str, body: str) -> Release:
    heading = RELEASE_HEADING.fullmatch(title)
    if heading is None:
        raise ReleaseError(f"{CHANGELOG} has the heading '## {title}' where '## X.Y.Z - YYYY-MM-DD' belongs")
    version, day = heading.groups()
    try:
        date.fromisoformat(day)
    except ValueError as error:
        raise ReleaseError(f"{CHANGELOG} dates {version} {day}: {error}") from error
    notes = body.strip()
    if not notes:
        raise ReleaseError(f"{CHANGELOG} has no notes for {version}")
    return Release(version, notes)


def parse_changelog(text: str) -> Changelog:
    preamble, *parts = HEADING.split(text)
    sections = list(zip(parts[::2], parts[1::2]))
    unreleased = sections.pop(0)[1].strip() if sections and sections[0][0] == "Unreleased" else ""
    releases = tuple(parse_release(title, body) for title, body in sections)
    if not releases:
        raise ReleaseError(f"{CHANGELOG} has no dated release")
    order = [version_order(release.version) for release in releases]
    if any(newer <= older for newer, older in zip(order, order[1:])):
        raise ReleaseError(f"{CHANGELOG} must list each release once, newest first")
    return Changelog(preamble, unreleased, "".join(f"## {title}{body}" for title, body in sections), releases)


def latest_version(tags: Iterable[str]) -> str:
    versions = [match[1] for match in map(RELEASE_TAG.fullmatch, tags) if match]
    if not versions:
        raise ReleaseError("this checkout has no release tag such as v0.3.0; fetch the tags first")
    return max(versions, key=version_order)


def next_minor(version: str) -> str:
    major, minor, _ = version.split(".", 2)
    return f"{major}.{int(minor) + 1}.0"


def default_entry(tagged: BloodPin, current: BloodPin) -> str:
    entry = DEFAULT_SENTENCE.format(current.default)
    if version_order(current.oldest) > version_order(tagged.oldest):
        entry += FLOOR_SENTENCE.format(tagged.oldest, current.oldest)
    return entry


def add_changed_entry(unreleased: str, entry: str) -> str:
    groups = [group.strip() for group in CHANGE_GROUP.split(unreleased) if group.strip()]
    titles = [group.partition("\n")[0] for group in groups]
    if "### Changed" in titles:
        index = titles.index("### Changed")
        entries = groups[index].removeprefix("### Changed").strip()
        groups[index] = f"### Changed\n\n{entry}\n{entries}".strip()
    else:
        later = (index for index, title in enumerate(titles) if title.startswith("### ") and title != "### Added")
        groups.insert(next(later, len(groups)), f"### Changed\n\n{entry}")
    return "\n\n".join(groups)


def state_default(unreleased: str, tagged: BloodPin, current: BloodPin) -> str:
    entry = default_entry(tagged, current)
    stated = DEFAULT_ENTRY.search(unreleased)
    if stated is None:
        return add_changed_entry(unreleased, entry)
    if stated[1] == current.default:
        return unreleased
    return unreleased[: stated.start()] + entry + unreleased[stated.end() :]


def propose_release(text: str, tags: Iterable[str], tagged: BloodPin, current: BloodPin, day: date) -> Proposal | None:
    latest = latest_version(tags)
    changelog = parse_changelog(text)
    if version_order(current.default) <= version_order(tagged.default):
        return None
    if version_order(changelog.releases[0].version) > version_order(latest):
        return None
    version = next_minor(latest)
    notes = state_default(changelog.unreleased, tagged, current)
    dated = f"## Unreleased\n\n## {version} - {day.isoformat()}\n\n{notes}\n\n"
    return Proposal(version, changelog.preamble + dated + changelog.released)


def covers(proposed: str, proposal: Proposal) -> bool:
    heading = re.compile(rf"^## {re.escape(proposal.version)} - .*$", re.MULTILINE)
    return heading.sub("", proposed, count=1) == heading.sub("", proposal.changelog, count=1)


def plan_tag(text: str, tags: Iterable[str], current: BloodPin) -> dict[str, object]:
    tags = set(tags)
    latest = latest_version(tags)
    release = parse_changelog(text).releases[0]
    tag = f"v{release.version}"
    if tag in tags:
        return {"should_tag": False, "tag": tag, "notes": release.notes}
    if version_order(release.version) < version_order(latest):
        raise ReleaseError(f"{CHANGELOG} starts at {release.version}, but v{latest} is already tagged; add the notes for {latest} or date a newer release")
    stated = DEFAULT_ENTRY.search(release.notes)
    if stated is not None and stated[1] != current.default:
        raise ReleaseError(f"{CHANGELOG} says that {release.version} has Blood v{stated[1]}, but {PIN} has v{current.default}; correct the notes")
    return {"should_tag": True, "tag": tag, "notes": release.notes}


def git(*arguments: str) -> str:
    return run("git", *arguments).decode("utf-8")


def has_manual_edits(branch: str, committer_email: str) -> bool:
    committers = git("log", "--format=%ce", f"HEAD..{branch}").splitlines()
    files = git("diff", "--name-only", f"HEAD...{branch}").splitlines()
    return committers != [committer_email] or files != [str(CHANGELOG)]


def prepare(verified: str | None, branch: str | None, committer_email: str) -> dict[str, object]:
    if verified and git("rev-parse", f"{verified}:{PIN}") != git("rev-parse", f"HEAD:{PIN}"):
        return {"action": "none", "message": f"{PIN} changed after {verified} was verified, so the run for the newer pins decides"}
    tags = git("tag", "--list").splitlines()
    latest = latest_version(tags)
    tagged = parse_blood_pin(git("show", f"v{latest}:{PIN}"))
    current = parse_blood_pin(PIN.read_text(encoding="utf-8"))
    changelog = CHANGELOG.read_text(encoding="utf-8")
    proposal = propose_release(changelog, tags, tagged, current, datetime.now(timezone.utc).date())
    if proposal is None:
        dated = parse_changelog(changelog).releases[0].version
        return {
            "action": "none",
            "message": f"No release to prepare: v{latest} has Blood v{tagged.default}, main has v{current.default}, and {CHANGELOG} starts at {dated}",
        }
    plan = {
        "tag": f"v{proposal.version}",
        "message": f"v{proposal.version} moves the default release from Blood v{tagged.default} to v{current.default}",
    }
    if branch and has_manual_edits(branch, committer_email):
        return {**plan, "action": "leave", "message": f"{branch} has manual edits, so it stays as it is"}
    if branch and covers(git("show", f"{branch}:{CHANGELOG}"), proposal):
        return {**plan, "action": "keep"}
    CHANGELOG.write_text(proposal.changelog, encoding="utf-8")
    return {**plan, "action": "update"}


def find_release_commit(version: str) -> str:
    introduced: str | None = None
    for commit in git("log", "--first-parent", "--format=%H", "--", str(CHANGELOG)).splitlines():
        try:
            text = git("show", f"{commit}:{CHANGELOG}")
            releases = parse_changelog(text).releases
        except (BumpError, ReleaseError):
            break
        if releases[0].version == version:
            introduced = commit
        else:
            break
    if introduced is None:
        raise ReleaseError(f"no commit on HEAD introduced {version} in {CHANGELOG}")
    return introduced


def tag() -> dict[str, object]:
    tags = set(git("tag", "--list").splitlines())
    latest = latest_version(tags)
    release = parse_changelog(CHANGELOG.read_text(encoding="utf-8")).releases[0]
    name = f"v{release.version}"
    if name in tags:
        tagged = next(
            (item for item in parse_changelog(git("show", f"{name}:{CHANGELOG}")).releases if item.version == release.version),
            None,
        )
        if tagged is None:
            raise ReleaseError(f"{name}:{CHANGELOG} has no release notes for {release.version}")
        return {"should_tag": False, "tag": name, "commit": git("rev-list", "-n", "1", name).strip(), "notes": tagged.notes}
    if version_order(release.version) < version_order(latest):
        raise ReleaseError(f"{CHANGELOG} starts at {release.version}, but v{latest} is already tagged; add the notes for {latest} or date a newer release")
    commit = find_release_commit(release.version)
    plan = plan_tag(git("show", f"{commit}:{CHANGELOG}"), tags, parse_blood_pin(git("show", f"{commit}:{PIN}")))
    return {**plan, "commit": commit}


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Plan a blood-nix release from CHANGELOG.md, the pinned Blood releases and the tags.")
    commands = parser.add_subparsers(dest="command", required=True)
    preparing = commands.add_parser("prepare", help=f"date {CHANGELOG} for the next minor release if the default Blood release is new")
    preparing.add_argument("--verified", help="commit whose pinned releases were rebuilt from source")
    preparing.add_argument("--branch", help="branch of the open release pull request")
    preparing.add_argument("--committer-email", required=True, help="committer of the commits that this automation owns")
    commands.add_parser("tag", help=f"print the tag and the notes for the newest release in {CHANGELOG}")
    options = parser.parse_args(argv)
    try:
        if options.command == "prepare":
            plan = prepare(options.verified, options.branch, options.committer_email)
        else:
            plan = tag()
    except (BumpError, ReleaseError, OSError, ValueError, KeyError) as error:
        print(f"release: {error}", file=sys.stderr)
        return 1
    print(json.dumps(plan))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
