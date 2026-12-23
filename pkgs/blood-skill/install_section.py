from __future__ import annotations

from pathlib import Path
import sys

HEADING = "## Install"
NEXT_HEADING = "## Where to read next"


def install_section(text: str) -> str:
    offsets: list[int] = []
    for heading in (HEADING, NEXT_HEADING):
        marker = f"\n{heading}\n"
        count = text.count(marker)
        if count != 1:
            raise ValueError(f"SKILL.md contains {heading!r} {count} times, expected once")
        offsets.append(text.index(marker) + 1)
    start, end = offsets
    if start >= end:
        raise ValueError(f"SKILL.md no longer places {HEADING!r} before {NEXT_HEADING!r}")
    return text[start:end]


def main() -> int:
    source, target = (Path(argument) for argument in sys.argv[1:])
    try:
        section = install_section(source.read_text(encoding="utf-8"))
    except ValueError as error:
        print(f"install_section: {error}", file=sys.stderr)
        return 1
    target.write_text(section, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
