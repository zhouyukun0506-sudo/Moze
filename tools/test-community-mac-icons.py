#!/usr/bin/env python3
"""Tamper tests for the Community macOS AppIcon checker."""
import importlib.util
import json
import shutil
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CHECKER = ROOT / "tools/check-community-mac-icons.py"
ICONSET = "android/macos_host/macos/Runner/Assets.xcassets/AppIcon.appiconset"
spec = importlib.util.spec_from_file_location("community_mac_icons", CHECKER)
icons = importlib.util.module_from_spec(spec)
spec.loader.exec_module(icons)


class MacIconTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        for rel in ("upstream/public/app-icon.svg", "android/flutter_module/assets/brand/moze_logo.svg"):
            target = self.root / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / rel, target)
        target = self.root / ICONSET
        target.mkdir(parents=True)
        for item in (ROOT / ICONSET).iterdir():
            shutil.copyfile(item, target / item.name)

    def test_complete_set_passes(self):
        self.assertEqual(len(icons.check(self.root)), 10)

    def test_missing_png_rejected(self):
        (self.root / ICONSET / "app_icon_64.png").unlink()
        with self.assertRaisesRegex(ValueError, "not a PNG input|missing or linked|dimensions|files differ"):
            icons.check(self.root)

    def test_wrong_dimensions_rejected(self):
        target = self.root / ICONSET / "app_icon_64.png"
        shutil.copyfile(self.root / ICONSET / "app_icon_32.png", target)
        with self.assertRaisesRegex(ValueError, "dimensions mismatch"):
            icons.check(self.root)

    def test_corrupt_chunk_rejected(self):
        target = self.root / ICONSET / "app_icon_16.png"
        data = bytearray(target.read_bytes())
        data[20] ^= 0xFF
        target.write_bytes(bytes(data))
        with self.assertRaisesRegex(ValueError, "CRC mismatch"):
            icons.check(self.root)

    def test_extra_file_rejected(self):
        (self.root / ICONSET / "app_icon_2048.png").write_bytes(b"not a png")
        with self.assertRaisesRegex(ValueError, "differ from Contents.json"):
            icons.check(self.root)

    def test_contents_scale_or_filename_rejected(self):
        manifest = self.root / ICONSET / "Contents.json"
        spec_data = json.loads(manifest.read_text())
        spec_data["images"][0]["filename"] = "app_icon_32.png"
        manifest.write_text(json.dumps(spec_data))
        with self.assertRaises(ValueError):
            icons.check(self.root)

    def test_changed_vector_source_rejected(self):
        (self.root / "upstream/public/app-icon.svg").write_text("<svg/>")
        with self.assertRaisesRegex(ValueError, "vector source changed"):
            icons.check(self.root)

    def test_unapproved_flutter_mark_rejected(self):
        (self.root / "android/flutter_module/assets/brand/moze_logo.svg").write_text("<svg/>")
        with self.assertRaisesRegex(ValueError, "differs from the Flutter brand mark"):
            icons.check(self.root)


if __name__ == "__main__":
    unittest.main()
