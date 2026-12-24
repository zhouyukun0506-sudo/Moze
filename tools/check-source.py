"""Check the Git index. No network, package installation or device access."""
import hashlib
import json
import subprocess
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT)


def forbidden(name):
    path = PurePosixPath(name.lower())
    excluded = {
        "private", ".git", ".gradle", ".android", ".ios", ".dart_tool", "node_modules", "ephemeral", ".kotlin", "__pycache__",
        "enterprise", "dist", "dist-server", "dist-companion", "build", "pods",
        "staged", "outputs", "rescue503", "flutter-sdk", "sources", "jnilibs",
    }
    if excluded.intersection(path.parts):
        return True
    if path.name.startswith(".env") and path.name != ".env.example":
        return True
    if path.name in {".ds_store", "local.properties", "key.properties", ".npmrc",
                     "google-services.json", "googleservice-info.plist", "id_rsa", "id_ed25519"}:
        return True
    if path.suffix in {".gguf", ".safetensors", ".pem", ".key", ".keystore", ".jks", ".p8", ".p12", ".cer", ".pfx",
                       ".mobileprovision", ".provisionprofile", ".db", ".sqlite", ".sqlite3",
                       ".log", ".apk", ".aab", ".ipa", ".dmg", ".zip", ".gz", ".dylib",
                       ".so", ".aar", ".exe", ".node", ".bundle", ".class"}:
        return True
    if path.suffix == ".jar" and name != "android/gradle/wrapper/gradle-wrapper.jar":
        return True
    return str(path).startswith(("android/macos_host/macos/runner/resources/",
                                 "android/app/src/main/assets/app/",
                                 "android/app/src/main/assets/harnesses/",
                                 "android/app/src/main/assets/asset-manifest.json"))


def main():
    files = set()
    errors = []
    for row in git("ls-files", "-s", "-z").split(b"\0"):
        if not row:
            continue
        metadata, name = row.decode().split("\t", 1)
        mode, _, stage = metadata.split()
        files.add(name)
        if mode not in ("100644", "100755") or stage != "0" or forbidden(name):
            errors.append(f"Unexpected index entry: {name}")
    for name in ("LICENSE", "NOTICE.md", "upstream/LICENSE", "upstream/NOTICE", "upstream/LICENSING.md",
                 "android/flutter_module/fl_style/LICENSE", "android/flutter_module/fl_style/NOTICE.md",
                 "android/app/src/main/assets/fonts/OFL.txt", "scripts/android-runtime/android-bootstrap.mjs"):
        if name not in files:
            errors.append(f"Missing file: {name}")
    if "LICENSE" in files:
        license_text = git("show", ":LICENSE").replace(b"\r\n", b"\n")
        gplv3_sha256 = "3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986"
        if hashlib.sha256(license_text).hexdigest() != gplv3_sha256:
            errors.append("LICENSE differs from the reviewed GPLv3 text")
    for name in ("README.md", "NOTICE.md", "CONTRIBUTING.md"):
        if name not in files or b"GPL-3.0-only" not in git("show", ":" + name):
            errors.append(f"Missing GPL-3.0-only declaration: {name}")
    spec = json.loads(git("show", ":android/release/pair.json"))
    if {"androidSignerSha256", "macTeam"}.intersection(spec["previousLocalPair"]):
        errors.append("Keep signing identities outside pair.json")
    if spec["runtimeLock"] != "community-runtime-lock.json" or "android/release/runtime-lock.json" in files:
        errors.append("Use only the Community runtime lock")
    for path, marker in {
        "android/app/build.gradle.kts": b'gradleProperty("mozeReleaseProfile").orElse("community-byo")',
        "android/macos_host/macos/Runner/Configs/AppInfo.xcconfig": b"MOZE_RUNTIME_PROFILE = community-byo",
    }.items():
        if marker not in git("show", ":" + path):
            errors.append(f"Expected Community build settings: {path}")
    paths = ["android", "scripts", "tools", "patches"]
    check = subprocess.run(["git", "grep", "--cached", "-IlE",
                            r"/Users/[^/]+/(Library|Applications|Documents|Desktop|Downloads)/|^-----BEGIN ([A-Z]+ )?PRIVATE KEY-----",
                            "--", *paths], cwd=ROOT, capture_output=True, text=True)
    if check.returncode not in (0, 1):
        raise SystemExit(check.stderr)
    errors.extend(f"Review personal path or key: {f}" for f in check.stdout.splitlines())
    endpoint_check = subprocess.run(
        ["git", "grep", "--cached", "-IlE",
         r"(^|[^A-Za-z0-9.-])([A-Za-z0-9-]+\.)*(sslip\.io|nip\.io|xip\.io)\b",
         "--", "android/flutter_module/lib", "android/flutter_module/test", "upstream/server"],
        cwd=ROOT, capture_output=True, text=True)
    if endpoint_check.returncode not in (0, 1):
        raise SystemExit(endpoint_check.stderr)
    errors.extend(
        f"Review IP-derived hostname literal (use a neutral example domain): {f}"
        for f in endpoint_check.stdout.splitlines())
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"Checked {len(files)} indexed files for excluded paths, file types and notices.")


if __name__ == "__main__":
    main()
