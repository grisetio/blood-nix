from __future__ import annotations

import argparse
import difflib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import sys
import tempfile
from typing import NamedTuple

SECTION = "### Native UI"
APP_MEMBER = "app"
MEMBER_PATH = re.compile(r"[\w.-]+(?:/[\w.-]+)*", re.ASCII)
SECTION_BOUNDARY = re.compile(r"#{1,3}[ \t]")
FENCE = re.compile(r"[ \t]*(`{3,}|~{3,})")
COPY_COMMAND = re.compile(r'^cp -r --no-preserve=mode "\$source"/pkg/\{([\w.,-]+)\} pkg/$', re.ASCII | re.MULTILINE)
WORKSPACE_MEMBERS = re.compile(r"^Workspace\s*\{\s*members:\s*(\[[^\[\]]*\])\s*\}$", re.MULTILINE)


class WorkspaceError(Exception):
    pass


class Package(NamedTuple):
    path: PurePosixPath
    deps: list[str]


def require_inside(source: Path, path: Path) -> None:
    try:
        resolved = path.resolve(strict=True)
    except OSError as error:
        raise WorkspaceError(f"{path} does not exist: {error}") from error
    if source.resolve() not in resolved.parents:
        raise WorkspaceError(f"{path} leads to {resolved}, outside {source}")


def parse_member_path(name: str, path: object, source: Path) -> PurePosixPath:
    if not isinstance(path, str) or MEMBER_PATH.fullmatch(path) is None or not {".", ".."}.isdisjoint(path.split("/")):
        raise WorkspaceError(f"the path of {name} is not a clean relative path: {json.dumps(path)}")
    require_inside(source, source / path)
    if not (source / path).is_dir():
        raise WorkspaceError(f"the path of {name} is not a directory: {path}")
    return PurePosixPath(path)


def package_info(blood: Path, source: Path, home: Path, name: str) -> Package:
    result = subprocess.run(
        [blood.absolute(), "--json", "pkg", "info", name],
        cwd=source,
        env={**os.environ, "HOME": str(home), "BLOOD_OFFLINE": "1"},
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
    )
    log = f"status {result.returncode}\n{result.stdout}{result.stderr}".strip()
    try:
        info = json.loads(result.stdout)
    except ValueError as error:
        raise WorkspaceError(f"blood pkg info {name} printed no JSON: {log}") from error
    if result.returncode != 0 or not isinstance(info, dict) or info.get("ok") is not True or info.get("name") != name:
        raise WorkspaceError(f"blood pkg info {name} did not describe {name}: {log}")
    origin, deps = info.get("source"), info.get("deps")
    if not isinstance(origin, dict) or origin.get("kind") != "workspace":
        raise WorkspaceError(f"{name} is not a workspace package: {json.dumps(origin)}")
    if not isinstance(deps, list) or not all(isinstance(dep, str) for dep in deps):
        raise WorkspaceError(f"the dependencies of {name} are not a list of names: {json.dumps(deps)}")
    return Package(parse_member_path(name, origin.get("path"), source), deps)


def resolve_members(blood: Path, source: Path, roots: list[str]) -> list[PurePosixPath]:
    paths: dict[str, PurePosixPath] = {}
    pending = list(roots)
    with tempfile.TemporaryDirectory() as home:
        while pending:
            name = pending.pop()
            if name not in paths:
                package = package_info(blood, source, Path(home), name)
                paths[name] = package.path
                pending.extend(package.deps)
    return sorted(set(paths.values()))


def copy_roots(members: list[PurePosixPath]) -> list[PurePosixPath]:
    roots: list[PurePosixPath] = []
    for member in sorted(members):
        if not any(member.is_relative_to(root) for root in roots):
            roots.append(member)
    return roots


def render_workspace(members: list[PurePosixPath]) -> str:
    return f"Workspace {{\n    members: {json.dumps([str(member) for member in members])}\n}}\n"


def stage(source: Path, members: list[PurePosixPath], out: Path) -> None:
    def refuse_escaping_links(directory: str, names: list[str]) -> list[str]:
        for name in names:
            require_inside(source, Path(directory, name))
        return []

    out.mkdir()
    for root in copy_roots(members):
        shutil.copytree(source / root, out / root, ignore=refuse_escaping_links)
    (out / "workspace.blood").write_text(render_workspace(members), encoding="utf-8")


def section_code_blocks(markdown: str) -> list[str]:
    blocks: list[str] = []
    block: list[str] = []
    fence: str | None = None
    sections = 0
    inside = False
    for line in markdown.splitlines():
        marker = FENCE.match(line)
        if fence is None:
            if marker:
                fence = marker.group(1)
                block = []
            elif SECTION_BOUNDARY.match(line):
                inside = line.rstrip() == SECTION
                sections += inside
        elif marker and marker.group(1).startswith(fence) and line.strip() == marker.group(1):
            fence = None
            if inside:
                blocks.append("\n".join(block))
        else:
            block.append(line)
    if sections != 1:
        raise WorkspaceError(f"expected one {SECTION!r} section, found {sections}")
    if fence is not None:
        raise WorkspaceError("a code block is never closed")
    return blocks


def only_match(blocks: list[str], pattern: re.Pattern[str], description: str) -> str:
    matches = [match for block in blocks for match in pattern.findall(block)]
    if len(matches) != 1:
        raise WorkspaceError(f"expected one {description} in {SECTION!r}, found {len(matches)}")
    return matches[0]


def documented_copies(blocks: list[str]) -> list[str]:
    names = only_match(blocks, COPY_COMMAND, 'cp -r --no-preserve=mode "$source"/pkg/{...} pkg/ command')
    return [f"pkg/{name}" for name in names.split(",")]


def documented_members(blocks: list[str]) -> list[str]:
    members = only_match(blocks, WORKSPACE_MEMBERS, "Workspace { members: [...] } block")
    try:
        parsed = json.loads(members)
    except ValueError as error:
        raise WorkspaceError(f"cannot read the workspace members {members}: {error}") from error
    if not all(isinstance(member, str) for member in parsed):
        raise WorkspaceError(f"the workspace members are not all strings: {members}")
    return parsed


def readme_differences(markdown: str, members: list[PurePosixPath]) -> list[str]:
    blocks = section_code_blocks(markdown)
    comparisons = (
        ("copied directories", documented_copies(blocks), [str(root) for root in copy_roots(members)]),
        ("workspace members", documented_members(blocks), [APP_MEMBER, *(str(member) for member in members)]),
    )
    return [
        line
        for label, documented, resolved in comparisons
        for line in difflib.unified_diff(sorted(documented), sorted(resolved), f"documented {label}", f"required {label}", lineterm="")
    ]


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Resolve the workspace packages that Blood packages need.")
    commands = parser.add_subparsers(dest="command", required=True)
    for command, target, description in (
        ("stage", "--out", "Copy the packages into a workspace of their own."),
        ("check-readme", "--readme", f"Fail unless {SECTION!r} copies and lists the packages."),
    ):
        subparser = commands.add_parser(command, description=description)
        for option in ("--blood", "--source", target):
            subparser.add_argument(option, type=Path, required=True)
        subparser.add_argument("roots", nargs="+", metavar="package")
    options = parser.parse_args(argv)
    try:
        members = resolve_members(options.blood, options.source, options.roots)
        if options.command == "stage":
            stage(options.source, members, options.out)
            return 0
        differences = readme_differences(options.readme.read_text(encoding="utf-8"), members)
    except WorkspaceError as error:
        print(f"ui-workspace: {error}", file=sys.stderr)
        return 1
    if differences:
        print(f"ui-workspace: {SECTION!r} in {options.readme} does not match what {' and '.join(options.roots)} need:", file=sys.stderr)
        print("\n".join(differences), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
