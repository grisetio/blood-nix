from __future__ import annotations

import argparse
from pathlib import Path
import sys

from grammars import load_language
import tree_sitter

QUERIES = ("brackets", "highlights", "indents", "outline")


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Load the Blood grammar, compile its queries and parse Blood sources.")
    parser.add_argument("grammar", type=Path)
    parser.add_argument("sources", type=Path, nargs="+")
    options = parser.parse_args(argv)

    language = load_language(options.grammar, "blood")
    queries = {
        name: tree_sitter.Query(language, (options.grammar / "queries" / f"{name}.scm").read_text(encoding="utf-8"))
        for name in QUERIES
    }
    blood = tree_sitter.Parser(language)
    files = sorted(path for source in options.sources for path in source.rglob("*.blood"))
    broken: list[Path] = []
    captures = dict.fromkeys(QUERIES, 0)
    for path in files:
        root = blood.parse(path.read_bytes()).root_node
        if root.has_error:
            broken.append(path)
        for name, query in queries.items():
            captures[name] += sum(map(len, tree_sitter.QueryCursor(query).captures(root).values()))
    print(f"parsed {len(files)} files, {len(broken)} with errors; captures: {captures}")
    for path in broken:
        print(f"syntax error in {path}", file=sys.stderr)
    unused = [name for name, count in captures.items() if count == 0]
    for name in unused:
        print(f"queries/{name}.scm captured nothing", file=sys.stderr)
    return 1 if broken or unused or not files else 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
