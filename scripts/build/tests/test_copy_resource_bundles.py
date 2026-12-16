"""build-app.sh's bundle copy ships only reviewed bundles (PR #32 review).

    python3 -m unittest discover -s scripts/build/tests -p 'test_*.py'

Runs the production scripts/build/copy-resource-bundles.sh against a fixture
bin directory: the GPL LuxTTS data under its own name and under another name.
"""
from __future__ import annotations

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "copy-resource-bundles.sh"


class CopyResourceBundlesTests(unittest.TestCase):
    def setUp(self):
        self.dir = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.dir, ignore_errors=True)
        self.bin = self.dir / "bin"
        self.res = self.dir / "Resources"
        self.bin.mkdir()
        self.res.mkdir()
        self.bundle("KeyboardShortcuts_KeyboardShortcuts.bundle", "Localizable.strings")
        self.bundle("FluidAudio_LuxTtsG2pResources.bundle", "luxtts_en_us_lexicon.tsv.zz")

    def bundle(self, name: str, file: str):
        (self.bin / name).mkdir()
        (self.bin / name / file).write_text("x")

    def run_script(self):
        return subprocess.run([str(SCRIPT), str(self.bin), str(self.res)], capture_output=True, text=True)

    def shipped(self):
        return sorted(p.name for p in self.res.iterdir())

    def test_reviewed_bundles_ship_and_the_gpl_data_does_not(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.shipped(), ["KeyboardShortcuts_KeyboardShortcuts.bundle"])

    def test_the_gpl_data_under_another_name_stops_the_build(self):
        self.bundle("FutureLuxTts.bundle", "luxtts_en_us_lexicon.tsv.zz")
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unreviewed resource bundle FutureLuxTts.bundle", result.stderr)
        self.assertFalse((self.res / "FutureLuxTts.bundle").exists())

    def test_a_bundle_placed_in_the_app_by_another_step_is_caught(self):
        (self.res / "Stray.bundle").mkdir()
        result = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Stray.bundle", result.stderr)


if __name__ == "__main__":
    unittest.main()
