"""Synthetic archive checks only; no app or signing identity needed."""
import io
from pathlib import Path
import runpy
from tempfile import TemporaryDirectory
import unittest
from zipfile import ZipFile

gate = runpy.run_path(str(Path(__file__).resolve().parents[1] / "verify-local-candidate.py"))


class CandidateTests(unittest.TestCase):
    def test_checksums_are_exact_and_unique(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            files = [root / "a.apk", root / "b.zip"]
            for f in files:
                f.write_bytes(f.name.encode())
            sums = root / "SHA256SUMS-0.2.3.txt"
            records = [gate["file_digest"](f) + "  " + f.name + "\n" for f in files]
            for entries in [records[:1], records * 2, records + ["garbage\n"]]:
                sums.write_text("".join(entries))
                with self.assertRaises(ValueError):
                    gate["check_sums"](root, "0.2.3", files)
            sums.write_text("".join(records))
            self.assertEqual(len(gate["check_sums"](root, "0.2.3", files)), 2)
            files[1].write_bytes(b"changed")
            with self.assertRaises(ValueError):
                gate["check_sums"](root, "0.2.3", files)

    def test_unexpected_runtime_files_fail(self):
        with TemporaryDirectory() as tmp:
            file = Path(tmp) / "index.js"
            file.write_bytes(b"1")
            hashes = {"index.js": gate["file_digest"](file)}
            gate["compare_runtime"](hashes, file.parent)
            for other in [{}, {**hashes, "extra.js": "bad"}, {"index.js": "wrong"}]:
                with self.assertRaises(ValueError):
                    gate["compare_runtime"](other, file.parent)

    def test_community_candidate_requires_byo_scope(self):
        apk = {"assets/app/dist-server/index.js", "assets/app/npm/bin/npm-cli.js",
               "assets/cacert.pem", "lib/arm64-v8a/libnode.so", "lib/arm64-v8a/libmozepty.so",
               "lib/arm64-v8a/libmozeexec.so", "lib/arm64-v8a/libapp.so",
               "lib/arm64-v8a/libflutter.so"}
        mac = {"Moze.app/Contents/Resources/server/index.js",
               "Moze.app/Contents/Resources/companion/src/index.ts"}
        gate["community_archives"](apk, mac)
        with self.assertRaisesRegex(ValueError, "must not bundle a local model runtime"):
            gate["community_archives"](apk | {"lib/arm64-v8a/libllama_server.so"}, mac)
        with self.assertRaisesRegex(ValueError, "must not bundle a local model runtime"):
            gate["community_archives"](apk, mac | {"Moze.app/Contents/Helpers/llama-server"})
        with self.assertRaisesRegex(ValueError, "missing Community Android core"):
            gate["community_archives"](apk - {"assets/cacert.pem"}, mac)
        with self.assertRaisesRegex(ValueError, "missing Community Mac core"):
            gate["community_archives"](apk, mac - {"Moze.app/Contents/Resources/companion/src/index.ts"})

    def test_missing_policy_and_invalid_member_are_rejected(self):
        for entry in ["unrelated.js", "../outside", "data/../outside"]:
            with ZipFile(io.BytesIO(), "w") as z:
                z.writestr("index.js", b"1")
                z.writestr(entry, b"2")
                with self.assertRaises(ValueError):
                    gate["archive_js"](z, "")


if __name__ == "__main__":
    unittest.main()
