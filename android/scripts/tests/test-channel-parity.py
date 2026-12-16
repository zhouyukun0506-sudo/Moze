"""Offline negative controls for nested MethodChannel and argument drift."""
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch

gate = runpy.run_path(str(Path(__file__).resolve().parents[1] / "check-channel-parity.py"))

class ChannelGate(unittest.TestCase):
    def test_nested_file(self):
        with tempfile.TemporaryDirectory() as root:
            f = Path(root) / "features/iui/card.dart"
            f.parent.mkdir(parents=True)
            f.write_text('channel.invokeMapMethod<String, Object?>("testNested", {});')
            scan = gate["extract_dart_methods"]
            with patch.dict(scan.__globals__, {"DART_DIR": Path(root)}):
                self.assertEqual(scan(), {"testNested":{"features/iui/card.dart"}})

    def test_wrong_key_or_missing_handler_fails(self):
        source = gate["extract_dart_methods"]()
        kt = (gate["KT_DIR"] / "FlutterHomeActivity.kt").read_text()
        swift = gate["SWIFT_BRIDGE"].read_text()
        check = gate["contract_errors"]
        self.assertEqual(check(source,kt,swift), [])
        self.assertTrue(any("Android: getWidgetPayload" in e for e in
                            check(source,kt.replace('"getWidgetPayload"', '"other"'),swift)))
        self.assertTrue(any("macOS: saveWidgetState" in e for e in
                            check(source,kt,swift.replace('args["state"]', 'args["wrong"]'))))

if __name__ == "__main__":
    unittest.main()
