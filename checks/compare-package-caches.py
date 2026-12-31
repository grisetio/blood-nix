from __future__ import annotations

import argparse
from pathlib import Path
import stat
import sys

SKIPPED_TOP_LEVEL_NAMES = frozenset({"ffi-symbols", "git"})
DIRECTORY = ("directory",)


def describe(path: Path) -> tuple[object, ...]:
    mode = path.lstat().st_mode
    if stat.S_ISDIR(mode):
        return DIRECTORY
    if stat.S_ISLNK(mode):
        return ("symlink", path.readlink())
    if stat.S_ISREG(mode):
        return ("file", mode & 0o111, path.read_bytes())
    raise ValueError(f"{path}: a package cache holds only directories, symlinks and regular files")


def snapshot(cache: Path) -> dict[Path, tuple[object, ...]]:
    entries: dict[Path, tuple[object, ...]] = {}
    pending = [path for path in cache.iterdir() if path.name not in SKIPPED_TOP_LEVEL_NAMES]
    while pending:
        path = pending.pop()
        entry = describe(path)
        entries[path.relative_to(cache)] = entry
        if entry == DIRECTORY:
            pending.extend(path.iterdir())
    return entries


def differences(expected: Path, actual: Path) -> list[str]:
    left = snapshot(expected)
    right = snapshot(actual)
    found: list[str] = []
    for path in sorted(left.keys() | right.keys()):
        if path not in right:
            found.append(f"missing: {path}")
        elif path not in left:
            found.append(f"unexpected: {path}")
        elif left[path] != right[path]:
            found.append(f"changed: {path}")
    return found


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Fail if two Blood package caches hold different packages or receipts.")
    parser.add_argument("expected", type=Path)
    parser.add_argument("actual", type=Path)
    arguments = parser.parse_args(argv)
    found = differences(arguments.expected, arguments.actual)
    if found:
        print("\n".join(found), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
