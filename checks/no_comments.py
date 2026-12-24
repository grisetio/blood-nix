from __future__ import annotations

import argparse
from dataclasses import dataclass
import os
from pathlib import Path
import re
import sys

from grammars import load_language
import tree_sitter

SKIPPED_DIRECTORIES = frozenset({".direnv", ".git", ".run", ".work", "__pycache__", "fixtures"})
SKIPPED_FILES = frozenset({".git"})
PROSE_SUFFIXES = frozenset({".json", ".lock", ".md"})
BINARY_SUFFIXES = frozenset({".gif"})
PROSE_NAMES = frozenset({".editorconfig", ".gitignore", "LICENSE"})
GRAMMAR_BY_NAME = {".envrc": "bash", "Justfile": "just"}
GRAMMAR_BY_SUFFIX = {
    ".blood": "blood",
    ".js": "javascript",
    ".lua": "lua",
    ".nix": "nix",
    ".py": "python",
    ".rs": "rust",
    ".sh": "bash",
    ".toml": "toml",
    ".yaml": "yaml",
    ".yml": "yaml",
}
EMBEDDING_GRAMMARS = frozenset({"just", "nix", "yaml"})
EMBEDDED_COMMENT = re.compile(rb"^[ \t]*(#(?!!/).*)$", re.MULTILINE)


@dataclass(frozen=True, order=True)
class Comment:
    line: int
    text: str


class Grammars:
    def __init__(self, directory: Path) -> None:
        self._directory = directory
        self._parsers: dict[str, tree_sitter.Parser] = {}

    def parser(self, name: str) -> tree_sitter.Parser:
        if name not in self._parsers:
            self._parsers[name] = tree_sitter.Parser(load_language(self._directory / name, name))
        return self._parsers[name]


def grammar_for(path: Path) -> str | None:
    if path.name in PROSE_NAMES or path.suffix in PROSE_SUFFIXES or path.suffix in BINARY_SUFFIXES:
        return None
    grammar = GRAMMAR_BY_NAME.get(path.name) or GRAMMAR_BY_SUFFIX.get(path.suffix)
    if grammar is None:
        raise ValueError(f"{path}: no comment grammar is registered for this file type; add one to checks/no_comments.py")
    return grammar


def find_comments(source: bytes, grammar: str, grammars: Grammars) -> list[Comment]:
    found: set[Comment] = set()
    pending = [grammars.parser(grammar).parse(source).root_node]
    while pending:
        node = pending.pop()
        if "comment" not in node.type:
            pending.extend(node.children)
            continue
        text = source[node.start_byte : node.end_byte].decode("utf-8", "replace")
        line = node.start_point[0] + 1
        if not (line == 1 and text.startswith("#!")):
            found.add(Comment(line, text.strip().splitlines()[0]))
    if grammar in EMBEDDING_GRAMMARS:
        for match in EMBEDDED_COMMENT.finditer(source):
            line = source.count(b"\n", 0, match.start(1)) + 1
            found.add(Comment(line, match.group(1).decode("utf-8", "replace").strip()))
    return sorted(found)


def source_files(root: Path) -> list[Path]:
    files: list[Path] = []
    for directory, names, entries in os.walk(root):
        names[:] = sorted(name for name in names if name not in SKIPPED_DIRECTORIES)
        paths = (Path(directory, entry) for entry in entries if entry not in SKIPPED_FILES)
        files.extend(path for path in paths if path.is_file() and not path.is_symlink())
    return sorted(files)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Fail on comments in code; line-1 shebangs and fixtures are exempt.")
    parser.add_argument("root", type=Path)
    root = parser.parse_args(argv).root
    grammars = Grammars(Path(os.environ["BLOOD_NIX_GRAMMARS"]))
    failures: list[str] = []
    for path in source_files(root):
        relative = path.relative_to(root)
        try:
            grammar = grammar_for(relative)
        except ValueError as error:
            failures.append(str(error))
            continue
        if grammar is None:
            continue
        for comment in find_comments(path.read_bytes(), grammar, grammars):
            failures.append(f"{relative}:{comment.line}: {comment.text}")
    if failures:
        print("\n".join(failures), file=sys.stderr)
        print("no-comments: move each fact into a name, type, test, recipe or commit message", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
