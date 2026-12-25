from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys
from typing import Any

PINS = Path("pkgs/releases.json")


class PlanError(Exception):
    pass


def release_order(version: str) -> tuple[int, ...]:
    return tuple(int(number) for number in version.partition("-")[0].split("."))


def has_seed(release: dict[str, Any], system: str) -> bool:
    return system in (release.get("seed") or {}).get("hashes", {})


def skip_notice(pins: dict[str, Any], system: str, requested: str) -> str | None:
    releases = pins["releases"]
    version = requested.removeprefix("v") or pins["default"]
    if version not in releases:
        raise PlanError(f"{PINS} does not pin Blood {version}")
    if has_seed(releases[version], system):
        return None
    seeded = sorted((name for name, release in releases.items() if has_seed(release, system)), key=release_order)
    if version == pins["default"] or not seeded or release_order(version) >= release_order(seeded[0]):
        raise PlanError(f"Blood {version} should pin a seed compiler for {system}, but {PINS} has none, so its source was not verified")
    return f"Skipped Blood {version} on {system}: upstream published no seed compiler for {system} before Blood {seeded[0]}. Its source was not verified there."


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Print why a source check must be skipped, or nothing if it must run.")
    parser.add_argument("--system", required=True)
    parser.add_argument("--version", default="")
    options = parser.parse_args(argv)
    try:
        notice = skip_notice(json.loads(PINS.read_text(encoding="utf-8")), options.system, options.version)
    except PlanError as error:
        print(f"source-check-plan: {error}", file=sys.stderr)
        return 1
    if notice is not None:
        print(notice)
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
