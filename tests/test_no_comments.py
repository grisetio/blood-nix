from __future__ import annotations

import contextlib
import io
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "checks"))
import no_comments

CLEAN = {
    ".envrc": "use flake\n",
    "Justfile": 'url := "https://example.com/#x"\n\nbuild:\n    #!/usr/bin/env bash\n    echo "# text"\n',
    "a.blood": 'namespace a\n\npub fn url() -> str {\n    "https://example.com"\n}\n',
    "a.js": '#!/usr/bin/env node\nconst url = "https://example.com";\nconst text = `/* ${url} */`;\nmodule.exports = /[/]*text/;\n',
    "a.lua": 'local text = "-- text"\nreturn #text\n',
    "a.nix": '{url = "https://example.com/#x"; script = "\'\'${1}"; text = \'\'\n  #!/bin/sh\n  echo "$#"\n\'\';}\n',
    "a.py": '#!/usr/bin/env python3\nCOLOR = "#fff"\n',
    "a.rs": 'const URL: &str = "https://example.com";\n',
    "a.sh": '#!/usr/bin/env bash\necho "${#1} # text"\n',
    "a.toml": 'color = "#fff"\n',
    "a.yml": 'run: |\n  echo "a#b"\n',
    "LICENSE": "# skipped\n",
    "README.md": "# Title\n",
    "assets/logo.gif": "GIF89a",
    ".git/config": "# skipped\n",
    "checks/fixtures/a.sh": "# skipped\n",
}
COMMENTS = {
    ".envrc": ("use flake\n# note\n", 2),
    "Justfile": ("# note\nbuild:\n    echo\n", 1),
    "a.blood": ("namespace a\n\n/// note\npub fn a() {}\n", 3),
    "a.js": ("const a = 1;\nmodule.exports = a; // note\n", 2),
    "a.lua": ("local a = 1\n-- note\nreturn a\n", 2),
    "a.nix": ("{\n  a = 1; # note\n}\n", 2),
    "a.py": ("a = 1\n\nb = 2  # note\n", 3),
    "a.rs": ("fn main() {} // note\n", 1),
    "a.sh": ("#!/bin/sh\necho x # note\n", 2),
    "a.toml": ('name = "blood" # note\n', 1),
    "a.yml": ("a: 1\nb: 2 # note\n", 2),
    "block.js": ("module.exports = {\n  /** note */\n  a: 1,\n};\n", 2),
    "block.lua": ("return 1 --[[ note ]]\n", 1),
    "block.nix": ("/* note */ {}\n", 1),
    "embedded.nix": ("{\n  script = ''\n    # note\n    echo\n  '';\n}\n", 3),
    "embedded.yml": ("run: |\n  echo\n  # note\n", 3),
    "recipe/Justfile": ("build:\n    #!/usr/bin/env bash\n    # note\n    echo\n", 3),
    "late-shebang.sh": ("echo x\n#!/bin/sh\n", 2),
}


class NoCommentsTest(unittest.TestCase):
    def scan(self, files: dict[str, str]) -> tuple[int, str]:
        errors = io.StringIO()
        with tempfile.TemporaryDirectory() as directory, contextlib.redirect_stderr(errors):
            for name, text in files.items():
                path = Path(directory, name)
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text, encoding="utf-8")
            status = no_comments.main([directory])
        return status, errors.getvalue()

    def test_accepts_clean_files_shebangs_and_strings(self) -> None:
        self.assertEqual(self.scan(CLEAN), (0, ""))

    def test_reports_each_comment_once_at_its_line(self) -> None:
        for name, (text, line) in COMMENTS.items():
            with self.subTest(name):
                status, errors = self.scan({name: text})
                self.assertEqual(status, 1)
                hits = [entry for entry in errors.splitlines() if entry.startswith(f"{name}:")]
                self.assertEqual(len(hits), 1, errors)
                self.assertTrue(hits[0].startswith(f"{name}:{line}: "), errors)

    def test_rejects_file_types_it_cannot_scan(self) -> None:
        status, errors = self.scan({"a.c": "// note\n"})
        self.assertEqual(status, 1)
        self.assertIn("a.c: no comment grammar is registered", errors)

    def test_skips_git_worktree_file(self) -> None:
        status, errors = self.scan({".git": "gitdir: /tmp/main/.git/worktrees/branch\n", "a.py": "x = 1\n"})
        self.assertEqual((status, errors), (0, ""))


if __name__ == "__main__":
    unittest.main()
