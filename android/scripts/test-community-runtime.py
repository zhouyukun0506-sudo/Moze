import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
import zipfile

spec = importlib.util.spec_from_file_location("runtime_guard", Path(__file__).with_name("community-runtime.py"))
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


class ExclusionTests(unittest.TestCase):
    def test_filesystem_history_rejected_in_package(self):
        for path in ("app/.DS_Store", "app/._index.js", "__MACOSX/app/icons/notice.txt"):
            with self.subTest(path=path):
                with self.assertRaisesRegex(ValueError, "host filesystem metadata"):
                    guard.check_name(path)

    def test_nested_apple_metadata_rejected_in_archive(self):
        temp = io.BytesIO()
        with zipfile.ZipFile(temp, "w") as z:
            z.writestr("app/.DS_Store", b"private Finder history")
        nested = io.BytesIO()
        with zipfile.ZipFile(nested, "w") as z:
            z.writestr("payload.zip", temp.getvalue())
        with zipfile.ZipFile(nested) as z:
            with self.assertRaisesRegex(ValueError, "host filesystem metadata"):
                guard.archive_check(z)

    def test_raw_source_fingerprint_may_skip_but_never_hash_as_runtime(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "module.ts").write_text("export {};\n")
            (root / ".DS_Store").write_bytes(b"private Finder history")
            self.assertEqual(set(guard.path_summary(root, allow_source_metadata=True)), {"module.ts"})
            with self.assertRaisesRegex(ValueError, "host filesystem metadata"):
                guard.path_summary(root)
            with self.assertRaisesRegex(ValueError, "host filesystem metadata"):
                guard.directory_exclusion(root)

    def test_android_only_mcp_harness_and_no_optional_engine_executables(self):
        guard.android_archive_scope("assets/harnesses/android-mcp/server.mjs")
        guard.android_archive_scope("assets/app/npm/bin/npm-cli.js")
        for name in ("assets/harnesses/dsh/entry.mjs", "assets/harnesses/other/entry.mjs",
                     "assets/app/npm/node_modules/@openai/codex/package.json",
                     "lib/arm64-v8a/libopencode_cli.so"):
            with self.assertRaisesRegex(ValueError, "optional Android CLI"):
                guard.android_archive_scope(name)

    def test_mac_framework_bounded_links(self):
        for target, ok in [("Versions/A", True), ("../../../../../external", False), ("Current", False)]:
            with tempfile.TemporaryDirectory() as folder:
                path = Path(folder) / "mac.zip"
                with zipfile.ZipFile(path, "w") as z:
                    z.writestr("Moze.app/Contents/Info.plist", "<plist/>")
                    root = "Moze.app/Contents/Frameworks/Safe.framework/"
                    z.writestr(root + "Versions/A/Safe", b"safe")
                    entry = zipfile.ZipInfo(root + "Current")
                    entry.external_attr = 0o120777 << 16
                    z.writestr(entry, target)
                if ok:
                    guard.audit_artifact(path)
                else:
                    with self.assertRaisesRegex(ValueError, "framework link"):
                        guard.audit_artifact(path)

    def test_genuine_weight_signature_rejected_without_extension(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "payload.data").write_bytes(b"GGUF\0")
            with self.assertRaisesRegex(ValueError, "bundled weights"):
                guard.directory_exclusion(root)

if __name__ == "__main__":
    unittest.main()
