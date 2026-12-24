#!/usr/bin/env python3
import io
import json
import runpy
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ns=runpy.run_path(str(Path(__file__).resolve().parents[1]/"community-runtime.py"))
check=ns["check"]
scan=ns["archive_check"]
audit_dir=ns["directory_exclusion"]
summary=ns["summary"]
roots=ns["DIRS"]
model_magic=b"GGUF\x03\x00\x00\x00"


def package(files):
    b=io.BytesIO()
    with zipfile.ZipFile(b,"w") as z:
        for n,data in files.items(): z.writestr(n,data)
    b.seek(0)
    return b

class CommunityFixture(unittest.TestCase):
    def setUp(self):
        d=tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.root=Path(d.name).resolve()
    def put(self,path,data=b"fixture"):
        p=self.root/path
        p.parent.mkdir(parents=True,exist_ok=True)
        p.write_bytes(data)
        return p
    def test_public_guard_never_inherits_daily_lock(self):
        self.put("android/release/runtime-lock.json",b'{"schema":1}')
        for p in ("android","mac","both"):
            with self.assertRaisesRegex(ValueError,"no independently rebuilt"):
                check(self.root,p)
    def test_release_runtime_blocks_daily_profile_in_community_checkout(self):
        script = Path(__file__).resolve().parents[1] / "release-runtime.py"
        result = subprocess.run([sys.executable, "-B", str(script), "android", "--profile", "daily"],
                                cwd=script.parents[2], capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("community-byo", result.stdout + result.stderr)

    def test_public_guard_rejects_wrong_profile(self):
        self.put(ns["LOCK"],b'{"schema":1,"profile":"daily"}')
        with self.assertRaisesRegex(ValueError,"wrong Community"):
            check(self.root,"android")
    def test_no_model_or_runtime_in_flat_or_nested_archive(self):
        for path,data in [
            ("lib/arm64-v8a/libllama_server.so",b"ELF synthetic"),
            ("Payload/Moze.app/Contents/Helpers/llama-server",b"fixture"),
            ("assets/llm.gguf",b"no GGUF marker required"),
            ("assets/rename.dat",model_magic),
            ("assets/LOCAL.safetensors",b"weights"),
            ("assets/upstream/enterprise/index.js",b"private"),
            ("assets/things.jar",package({"runtime/weights.bin":model_magic}).getvalue()),
            ("dir/../escape.bin",b"fixture"),
            ("dir\\escape.bin",b"fixture"),
        ]:
            with self.subTest(path=path), zipfile.ZipFile(package({path:data})) as item:
                with self.assertRaises(ValueError): scan(item)
    def test_ordinary_resources_not_mistaken_for_local_model_weights(self):
        b=package({
            "lib/arm64-v8a/libmozepty.so":b"synthetic",
            "assets/flutter_assets/models/catalog.json":b"{}",
            "assets/harnesses/pkg.zip":package({"support/manifest.json":b"{}"}).getvalue(),
            "server/openai-compatible.js":b"const example = '.gguf';",
        })
        with zipfile.ZipFile(b) as a: scan(a)
    def test_actual_output_checks_links_and_model_magic(self):
        self.put("Resources/Flutter/data.json",b"{}")
        (self.root/"Resources/ref").symlink_to("Flutter")
        self.assertEqual(audit_dir(self.root)["profile"],"community-byo")
        self.put("Resources/sub/hidden.bin",model_magic)
        with self.assertRaisesRegex(ValueError,"bundled weights"):
            audit_dir(self.root)

if __name__=="__main__": unittest.main(verbosity=2)
