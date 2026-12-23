from __future__ import annotations

import importlib.util
from pathlib import Path
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "pkgs/blood-skill/install_section.py"
spec = importlib.util.spec_from_file_location("install_section", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

BEFORE = "# Blood\n\n## The CLI\n\ntext\n\n"
INSTALL = "## Install\n\nRun the installer.\n\n"
AFTER = "## Where to read next\n\nmore\n"


class InstallSectionTest(unittest.TestCase):
    def test_returns_exactly_the_install_section(self) -> None:
        self.assertEqual(module.install_section(BEFORE + INSTALL + AFTER), INSTALL)

    def test_rejects_a_missing_heading(self) -> None:
        with self.assertRaisesRegex(ValueError, "'## Install' 0 times"):
            module.install_section(BEFORE + AFTER)

    def test_rejects_a_repeated_heading(self) -> None:
        with self.assertRaisesRegex(ValueError, "'## Install' 2 times"):
            module.install_section(BEFORE + INSTALL + INSTALL + AFTER)

    def test_rejects_reordered_headings(self) -> None:
        with self.assertRaisesRegex(ValueError, "no longer places"):
            module.install_section(BEFORE + AFTER + "\n" + INSTALL)


if __name__ == "__main__":
    unittest.main()
