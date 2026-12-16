"""Offline fixtures: no app build, launch or install."""
import copy
import json
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch

gate = runpy.run_path(str(Path(__file__).resolve().parents[1] / "paired-release.py"))
PREV = {"version": "0.2.4", "build": 214, "androidSignerSha256": "a" * 64, "macTeam": "TESTTEAM"}
SPEC = {"schema": 1, "version": "0.3.0", "build": 300, "previousLocalPair": PREV}


class PairedRelease(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        android = self.root / "android"
        for folder in ("release", "app", "macos_host"):
            (android / folder).mkdir(parents=True)
        self.manifest = android / "release/pair.json"
        self.manifest.write_text(json.dumps(SPEC))
        self.gradle = android / "app/build.gradle.kts"
        self.gradle.write_text('  versionName = "0.3.0"\n  versionCode = 300\n')
        self.pubspec = android / "macos_host/pubspec.yaml"
        self.pubspec.write_text("version: 0.3.0+300\n")

    def test_mismatched_hosts(self):
        self.assertEqual(gate["pair"](self.root), SPEC)
        for file in [self.gradle, self.pubspec]:
            original = file.read_text()
            file.write_text(original.replace("300", "214"))
            with self.assertRaises(ValueError):
                gate["pair"](self.root)
            file.write_text(original)

    def test_no_downgrade(self):
        self.manifest.write_text(json.dumps({**SPEC, "previousLocalPair": {**PREV, "build": 300}}))
        with self.assertRaisesRegex(ValueError, "advance"):
            gate["pair"](self.root)

    def test_lock_drift(self):
        func = gate["fingerprint"]
        with patch.dict(func.__globals__, {"INPUTS": {"android": (".",)}}):
            before = {"schema": 1, "manifest": SPEC, "inputs": func(self.root)}
            gate["check_build"](before, self.root)
            (self.root / "android/pubspec.lock").write_text("changed")
            with self.assertRaisesRegex(ValueError, "drift"):
                gate["check_build"](before, self.root)

    def test_dirty_refusal(self):
        for allowed in [False, True]:
            with patch("subprocess.check_output", side_effect=[str(self.root), "M file", "abc", "def"]):
                if allowed:
                    self.assertTrue(gate["repository"](self.root, allowed)["dirty"])
                else:
                    with self.assertRaisesRegex(ValueError, "dirty"):
                        gate["repository"](self.root, allowed)

    def test_signed_upgrade_pins(self):
        report = {**PREV, "version": "0.3.0", "build": 300}
        gate["signer_check"](SPEC, report)
        for key in ["macTeam", "androidSignerSha256", "build"]:
            with self.assertRaises(ValueError):
                gate["signer_check"](SPEC, {**report, key: "changed"})

    def test_repeated_runtime_is_not_binary_identity(self):
        first = {"snapshot": {"manifest": SPEC, "dirtyTrial": False},
                 "artifacts": {**PREV, "version": "0.3.0", "build": 300, "runtimeJsFiles": 42,
                               "androidRuntimeSha256": "aa", "macRuntimeSha256": "bb",
                               "androidSpecific": [], "sha256": {"mac": "a"}}}
        second = copy.deepcopy(first)
        second["artifacts"]["sha256"]["mac"] = "b"
        self.assertFalse(gate["compare"](first, second)["archivesByteIdentical"])
        second["artifacts"]["macRuntimeSha256"] = "changed"
        with self.assertRaisesRegex(ValueError, "mismatch"):
            gate["compare"](first, second)
        first["snapshot"]["dirtyTrial"] = True
        with self.assertRaisesRegex(ValueError, "clean"):
            gate["compare"](first, first)


if __name__ == "__main__":
    unittest.main()
