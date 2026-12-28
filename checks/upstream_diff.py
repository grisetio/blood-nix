from __future__ import annotations

import argparse
from collections.abc import Callable, Iterator
import json
from pathlib import Path, PurePosixPath
import re
import sys
import tarfile
from typing import Any, NamedTuple

PINS = Path("pkgs/releases.json")
UPSTREAM = "https://github.com/anomalyco/blood"
CLI_PARSER = Path("compiler/drive/cli_parse.blood")
TARGET_PROFILES = Path("compiler/codegen/target_profile.blood")
CONTENT_ADDRESSED_STORE = "std-store"
TEST_DIRECTORIES = frozenset({"test", "tests"})
BUILD_HELP = re.compile(r'\bverb:\s*"build",\s*args_help:\s*"([^"]*)"')
EMIT_FLAG = re.compile(r"(?<![\w-])--emit(?![\w-])")
EMIT_GROUP = re.compile(r"\[((?:--\w[\w-]* \| )*)--emit (\w[\w-]*(?:\|\w[\w-]*)*)((?: \| --\w[\w-]*)*)\]")
BARE_FLAG = re.compile(r"--\w[\w-]*")
TARGET_NAMES = re.compile(r"\bfn target_names\([^{]*\{(.*?)^\}", re.DOTALL | re.MULTILINE)
TARGET_NAME = re.compile(r'=>\s*\(\s*"([^"]+)"\s*,\s*"[^"]+"\s*,?\s*\)')
MANIFEST_TOKEN = re.compile(
    r'//[^\r\n]*|""".*?"""|r(?P<hashes>#*)".*?"(?P=hashes)|"(?:[^"\\]|\\.)*"|[][{}:,]|[^][{}:,"\s/]+|/',
    re.DOTALL,
)
PLAIN_STRING = re.compile(r'"[^"\\$]+"')


class UpstreamDiffError(Exception):
    pass


class Release(NamedTuple):
    version: str
    source: Path
    archive: Path
    metadata: Path


def editor_paths(release: Release) -> set[str]:
    editors = release.source / "editors"
    shipped = {path: path.relative_to(release.source) for path in editors.rglob("*") if path.suffix != ".md"}
    return {
        f"{relative}/" if path.is_dir() else str(relative)
        for path, relative in shipped.items()
        if TEST_DIRECTORIES.isdisjoint(relative.parts)
    }


def release_assets(release: Release) -> set[str]:
    try:
        names = {asset["name"] for asset in json.loads(release.metadata.read_text(encoding="utf-8"))["assets"]}
        return {name.replace(release.version, "<version>") for name in names}
    except (AttributeError, KeyError, TypeError) as error:
        raise UpstreamDiffError(f"{release.metadata} is not a GitHub release: {error!r}") from error


def archive_executables(release: Release) -> set[str]:
    with tarfile.open(release.archive) as archive:
        paths = {PurePosixPath(member.name) for member in archive if member.mode & 0o111 and not member.isdir()}
    return {str(path) for path in paths if path.parts[:1] != (CONTENT_ADDRESSED_STORE,)}


def declared_libraries(manifest: str) -> Iterator[tuple[str, str]]:
    enclosing: list[str] = []
    field = word = ""
    for match in MANIFEST_TOKEN.finditer(manifest):
        token = match[0]
        if token.startswith("//"):
            continue
        if token == ":":
            field = word
        elif token in ("[", "{"):
            enclosing.append(field)
            field = ""
        elif token in ("]", "}"):
            enclosing.pop()
            field = ""
        elif field == "libs" or (enclosing[-1:] == ["libs"] and token != ","):
            if field == "libs" or not PLAIN_STRING.fullmatch(token):
                raise UpstreamDiffError(f"`libs` holds {token}, not a list of plain strings")
            yield enclosing[-2], token[1:-1]
        word = token


def native_libraries(release: Release) -> set[str]:
    libraries: set[str] = set()
    for path in (release.source / "pkg").rglob("package.blood"):
        relative = path.relative_to(release.source)
        try:
            declared = list(declared_libraries(path.read_text(encoding="utf-8")))
        except UpstreamDiffError as error:
            raise UpstreamDiffError(f"{relative}: {error}") from error
        libraries.update(f"{relative} {platform}: {library}" for platform, library in declared)
    return libraries


def only_match(pattern: re.Pattern[str], text: str, wanted: str) -> str:
    matches = pattern.findall(text)
    if len(matches) != 1:
        raise UpstreamDiffError(f"found {wanted} {len(matches)} times instead of once")
    return matches[0]


def standalone_groups(usage: str) -> list[str]:
    groups: list[str] = []
    depth = 0
    start = 0
    for index, character in enumerate(usage):
        if character == "[":
            if depth == 0:
                start = index
            depth += 1
        elif character == "]":
            depth -= 1
            if depth < 0:
                return []
            if (
                depth == 0
                and (start == 0 or usage[start - 1].isspace())
                and (index + 1 == len(usage) or usage[index + 1].isspace())
            ):
                groups.append(usage[start : index + 1])
    return groups if depth == 0 else []


def build_outputs(release: Release) -> set[str]:
    parser = (release.source / CLI_PARSER).read_text(encoding="utf-8")
    usage = only_match(BUILD_HELP, parser, f"the usage of `blood build` in {CLI_PARSER}")
    only_match(EMIT_FLAG, usage, "`--emit` in the usage of `blood build`")
    matched = [match for part in standalone_groups(usage) if (match := EMIT_GROUP.fullmatch(part))]
    if len(matched) != 1:
        raise UpstreamDiffError(f"cannot read the `--emit` group in the usage of `blood build`: {usage}")
    before, kinds, after = matched[0].groups()
    profiles = (release.source / TARGET_PROFILES).read_text(encoding="utf-8")
    arms = only_match(TARGET_NAMES, profiles, f"`fn target_names` in {TARGET_PROFILES}")
    targets = TARGET_NAME.findall(arms)
    if not targets:
        raise UpstreamDiffError(f"found no targets in {TARGET_PROFILES}")
    if len(targets) != arms.count("=>"):
        raise UpstreamDiffError(f"read {len(targets)} of the {arms.count('=>')} targets in {TARGET_PROFILES}")
    return {
        *(f"--emit={kind}" for kind in kinds.split("|")),
        *BARE_FLAG.findall(before + after),
        *(f"--target={target}" for target in targets),
    }


SURFACES: dict[str, Callable[[Release], set[str]]] = {
    "Editor support": editor_paths,
    "Release assets": release_assets,
    "Archive executables": archive_executables,
    "Native libraries": native_libraries,
    "Compiler outputs and targets": build_outputs,
}


def read_surface(title: str, release: Release) -> set[str]:
    try:
        entries = SURFACES[title](release)
    except UpstreamDiffError as error:
        raise UpstreamDiffError(f"{title} of Blood {release.version}: {error}") from error
    if not entries:
        raise UpstreamDiffError(f"{title} of Blood {release.version}: found nothing, so upstream moved it")
    return entries


def outermost(paths: set[str]) -> list[str]:
    return sorted(path for path in paths if f"{PurePosixPath(path).parent}/" not in paths)


def code_span(text: str) -> str:
    return "`" + "".join(character if character.isprintable() and character != "`" else "?" for character in text) + "`"


def render_report(previous: Release, current: Release) -> str:
    sections: list[str] = []
    for title in SURFACES:
        before, after = read_surface(title, previous), read_surface(title, current)
        changes = [f"- Added {code_span(entry)}" for entry in outermost(after - before)]
        changes += [f"- Removed {code_span(entry)}" for entry in outermost(before - after)]
        if changes:
            sections.append("\n".join([f"### {title}", "", *changes]))
    if not sections:
        return ""
    old, new = (f"[v{release.version}]({UPSTREAM}/releases/tag/v{release.version})" for release in (previous, current))
    comparison = f"{UPSTREAM}/compare/v{previous.version}...v{current.version}"
    summary = f"Blood {new} differs from {old} in what it ships ([full diff]({comparison})). Close this issue once blood-nix covers each change or needs nothing for it."
    return "\n\n".join([summary, *sections])


def pinned_position(pins: dict[str, Any], version: str) -> int:
    releases = list(pins["releases"])
    if version not in releases:
        raise UpstreamDiffError(f"{PINS} does not pin Blood {version}")
    return releases.index(version)


def newly_pinned(pins: dict[str, Any], before: dict[str, Any]) -> tuple[str, str] | None:
    previous, current = before["default"], pins["default"]
    return (previous, current) if pinned_position(pins, previous) < pinned_position(pins, current) else None


def requested_pair(pins: dict[str, Any], version: str, previous: str) -> tuple[str, str]:
    current = version.removeprefix("v") or pins["default"]
    position = pinned_position(pins, current)
    if not previous:
        if position == 0:
            raise UpstreamDiffError(f"{PINS} pins no release older than Blood {current}")
        return list(pins["releases"])[position - 1], current
    older = previous.removeprefix("v")
    if pinned_position(pins, older) >= position:
        raise UpstreamDiffError(f"Blood {older} is not older than Blood {current}")
    return older, current


def parse_arguments(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Report what a Blood release ships that an older one does not, and the reverse.")
    commands = parser.add_subparsers(dest="command", required=True)
    plan = commands.add_parser("plan", help="print the older and the newer release to compare, or nothing if the default did not advance")
    plan.add_argument("--before", type=Path, help=f"{PINS} before the push that changed it")
    plan.add_argument("--version", default="", help="newer release (default: the default release)")
    plan.add_argument("--previous", default="", help="older release (default: the one pinned before the newer release)")
    report = commands.add_parser("report", help="print the changes as Markdown, or nothing if there are none")
    for side in ("--previous", "--current"):
        report.add_argument(side, nargs=4, required=True, metavar=("VERSION", "SOURCE", "ARCHIVE", "METADATA"))
    return parser.parse_args(argv)


def run(options: argparse.Namespace) -> str:
    if options.command == "report":
        previous, current = (
            Release(version, Path(source), Path(archive), Path(metadata))
            for version, source, archive, metadata in (options.previous, options.current)
        )
        return render_report(previous, current)
    pins = json.loads(PINS.read_text(encoding="utf-8"))
    if options.before is None:
        return " ".join(requested_pair(pins, options.version, options.previous))
    return " ".join(newly_pinned(pins, json.loads(options.before.read_text(encoding="utf-8"))) or ())


def main(argv: list[str]) -> int:
    try:
        output = run(parse_arguments(argv))
    except (UpstreamDiffError, OSError, ValueError, tarfile.TarError) as error:
        print(f"upstream-diff: {error}", file=sys.stderr)
        return 1
    if output:
        print(output)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
