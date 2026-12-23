from __future__ import annotations

import importlib.util
from pathlib import Path
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "pkgs/blood-skill/compose_skill.py"
spec = importlib.util.spec_from_file_location("compose_skill", SCRIPT)
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)

INTRO = "---\nname: blood\n---\n\n# Blood\n\nIntro.\n\n"
BODY = "## Write this\n\n```md\n## Install\nfake\n```\n\n## The CLI\n\ntext\n\n"
INSTALL = "## Install\n\nRun curl install.sh from releases/download.\n\n"
NEXT = "## Further reading\n\nmore\n"
NIX_SECTION = "## Nix\n\nUse `github:grisetio/blood-nix`.\n"
README = (
    "# blood-nix\n\n"
    "## Quick start\n\nhi\n\n"
    "## Build a Blood package\n\nbuilder docs\n\n"
    "## Install with a module\n\nmodule docs\n\n"
    "## How the wrapper behaves\n\nwrapper docs\n\n"
    "## Update Blood\n\nupdate docs\n"
)


class ComposeSkillTest(unittest.TestCase):
    def test_inserts_nix_before_first_h2_and_drops_install_regardless_of_next_heading(self) -> None:
        result = module.compose_skill(INTRO + BODY + INSTALL + NEXT, NIX_SECTION)
        self.assertIn(INTRO + NIX_SECTION + "\n## Write this", result)
        self.assertIn("## Further reading", result)
        self.assertNotIn("Run curl install.sh", result)
        self.assertIn("```md\n## Install\nfake\n```", result)

    def test_drops_install_at_end_of_file(self) -> None:
        result = module.compose_skill(INTRO + BODY + INSTALL, NIX_SECTION)
        self.assertNotIn("install.sh", result)
        self.assertIn("## The CLI", result)

    def test_rejects_missing_or_duplicate_install_heading(self) -> None:
        with self.assertRaisesRegex(ValueError, "found 0"):
            module.compose_skill(INTRO + BODY + NEXT, NIX_SECTION)
        with self.assertRaisesRegex(ValueError, "found 2"):
            module.compose_skill(INTRO + BODY + INSTALL + INSTALL + NEXT, NIX_SECTION)

    def test_rejects_surviving_installer_reference(self) -> None:
        leaked = INTRO + "## A project\n\nRun install.sh.\n\n" + INSTALL + NEXT
        with self.assertRaisesRegex(ValueError, "install.sh"):
            module.compose_skill(leaked, NIX_SECTION)

    def test_extracts_nix_reference_sections_from_readme(self) -> None:
        ref = module.extract_nix_reference(README)
        self.assertTrue(ref.startswith("# Blood in Nix\n\n## Build a Blood package\n"))
        self.assertIn("builder docs", ref)
        self.assertIn("## How the wrapper behaves\n\nwrapper docs", ref)
        self.assertNotIn("module docs", ref)
        self.assertNotIn("update docs", ref)


if __name__ == "__main__":
    unittest.main()
