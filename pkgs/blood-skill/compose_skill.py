from __future__ import annotations

from pathlib import Path
import re
import sys

INSTALL_HEADING = "## Install"
README_SECTIONS = ("## Build a Blood package", "## How the wrapper behaves")
FORBIDDEN = ("install.sh", "releases/download", ".local/blood")
FENCE_RE = re.compile(r"^[ \t]*(`{3,}|~{3,})")


def find_h2_headings(text: str) -> list[tuple[str, int]]:
    headings: list[tuple[str, int]] = []
    fence_char: str | None = None
    fence_len = 0
    offset = 0
    for line in text.splitlines(keepends=True):
        stripped = line.rstrip("\r\n")
        match = FENCE_RE.match(stripped)
        if fence_char is None:
            if match:
                fence = match.group(1)
                fence_char = fence[0]
                fence_len = len(fence)
            elif stripped.startswith("## "):
                headings.append((stripped, offset))
        else:
            if match and match.group(1)[0] == fence_char and len(match.group(1)) >= fence_len and stripped[match.end() :].strip() == "":
                fence_char = None
                fence_len = 0
        offset += len(line)
    return headings


def section_span(text: str, heading: str) -> tuple[int, int]:
    headings = find_h2_headings(text)
    matches = [index for index, (title, _) in enumerate(headings) if title == heading]
    if len(matches) != 1:
        raise ValueError(f"expected {heading!r} once, found {len(matches)}")
    index = matches[0]
    start = headings[index][1]
    end = headings[index + 1][1] if index + 1 < len(headings) else len(text)
    return start, end


def compose_skill(skill_text: str, nix_section: str) -> str:
    install_start, install_end = section_span(skill_text, INSTALL_HEADING)
    without_install = skill_text[:install_start] + skill_text[install_end:]
    headings = find_h2_headings(without_install)
    if not headings:
        raise ValueError("SKILL.md contains no ## heading")
    first_heading = headings[0][1]
    block = nix_section.strip() + "\n\n"
    composed = without_install[:first_heading] + block + without_install[first_heading:]
    for pattern in FORBIDDEN:
        if pattern in composed:
            raise ValueError(f"composed SKILL.md still contains forbidden installer reference {pattern!r}")
    return composed


def extract_nix_reference(readme_text: str) -> str:
    parts = ["# Blood in Nix"]
    for heading in README_SECTIONS:
        start, end = section_span(readme_text, heading)
        parts.append(readme_text[start:end].strip())
    return "\n\n".join(parts) + "\n"


def main() -> int:
    if len(sys.argv) != 6:
        print(
            "usage: compose_skill.py SKILL.md nix-section.md README.md out-skill.md out-nix.md",
            file=sys.stderr,
        )
        return 2
    skill_path, nix_path, readme_path, out_skill, out_nix = (Path(arg) for arg in sys.argv[1:])
    try:
        composed = compose_skill(
            skill_path.read_text(encoding="utf-8"),
            nix_path.read_text(encoding="utf-8"),
        )
        reference = extract_nix_reference(readme_path.read_text(encoding="utf-8"))
    except ValueError as error:
        print(f"compose_skill: {error}", file=sys.stderr)
        return 1
    out_skill.write_text(composed, encoding="utf-8")
    out_nix.parent.mkdir(parents=True, exist_ok=True)
    out_nix.write_text(reference, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
