"""Check a local Android/Mac candidate pair against its own staged build.

No app installation or execution. This is not a public-distribution trust check:
a self-supplied checksum is not a pinned publisher identity or notarization.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import runpy
import stat
import subprocess
import tempfile
import zipfile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest(stream):
    h = hashlib.sha256()
    for chunk in iter(lambda: stream.read(1024 * 1024), b""):
        h.update(chunk)
    return h.hexdigest()


def file_digest(path):
    with path.open("rb") as stream:
        return digest(stream)


def check_sums(directory, version, pair):
    checks = {}
    for line in (directory / f"SHA256SUMS-{version}.txt").read_text().splitlines():
        match = re.fullmatch(r"([a-f0-9]{64})  ([^/]+)", line)
        require(match and match[2] not in checks, "invalid or duplicate checksum record")
        checks[match[2]] = match[1]
    require(set(checks) == {file.name for file in pair}, "expected exactly one Android and one Mac checksum")
    for file in pair:
        require(file.is_file() and not file.is_symlink() and file_digest(file) == checks[file.name],
                f"missing or changed candidate: {file.name}")
    return checks


def archive_js(archive, prefix, *, mac=False):
    seen, hashes = set(), {}
    for entry in archive.infolist():
        name = entry.filename
        path = PurePosixPath(name)
        require(name not in seen and not path.is_absolute() and ".." not in path.parts and
                name.rstrip("/") == str(path) and "\\" not in name, "invalid archive member")
        seen.add(name)
        if mac:
            require(path.parts[0] in {"Moze.app", "__MACOSX"}, "unexpected Mac archive root")
            if stat.S_ISLNK(entry.external_attr >> 16):
                target = PurePosixPath(archive.read(entry).decode())
                require(not target.is_absolute() and ".." not in target.parts, "invalid bundle symlink")
        if name.startswith(prefix) and name.endswith(".js") and not path.name.startswith("._"):
            with archive.open(entry) as stream:
                hashes[name[len(prefix):]] = digest(stream)
    require("index.js" in hashes and "server/moze-worker-policy.js" in hashes, "missing runtime entry or worker policy")
    return hashes


def compare_runtime(actual, source):
    expected = {p.relative_to(source).as_posix(): file_digest(p) for p in source.rglob("*.js")
                if not p.name.startswith("._")}
    require(actual == expected, f"candidate runtime differs from build input: {source.name}")
    return hashlib.sha256(json.dumps(actual, sort_keys=True).encode()).hexdigest()


def run(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT)


COMMUNITY_CORE_APK = {
    "assets/app/dist-server/index.js",
    "assets/app/npm/bin/npm-cli.js",
    "assets/cacert.pem",
    "lib/arm64-v8a/libnode.so",
    "lib/arm64-v8a/libmozepty.so",
    "lib/arm64-v8a/libmozeexec.so",
    "lib/arm64-v8a/libapp.so",
    "lib/arm64-v8a/libflutter.so",
}
COMMUNITY_MAC_REQUIRED = {
    "Moze.app/Contents/Resources/server/index.js",
    "Moze.app/Contents/Resources/companion/src/index.ts",
}
COMMUNITY_FORBIDDEN = (
    "lib/arm64-v8a/libllama_server.so",
    "Moze.app/Contents/Helpers/llama-server",
)


def community_archives(apk_names, mac_names):
    names = set(apk_names)
    require(COMMUNITY_CORE_APK <= names, "missing Community Android core input")
    require(COMMUNITY_MAC_REQUIRED <= set(mac_names), "missing Community Mac core input")
    require(not any(path in names or path in mac_names for path in COMMUNITY_FORBIDDEN),
            "Community candidate must not bundle a local model runtime")


def verify(directory, root, version, build):
    require(re.fullmatch(r"\d+\.\d+\.\d+", version) and build > 0, "invalid version/build")
    apk = directory / f"Moze-{version}-Android-arm64.apk"
    mac = directory / f"Moze-{version}-macOS-arm64.zip"
    sums = check_sums(directory, version, [apk, mac])
    sdk = Path(os.getenv("ANDROID_HOME") or os.getenv("ANDROID_SDK_ROOT") or Path.home() / "Library/Android/sdk")
    tools = sdk / "build-tools" / "36.0.0"
    signature = run(tools / "apksigner", "verify", "--verbose", "--print-certs", apk)
    signer = re.search(r"Signer #1 certificate SHA-256 digest: ([a-f0-9]{64})", signature)
    require(signer and "Verified using v2 scheme (APK Signature Scheme v2): true" in signature and
            "Number of signers: 1" in signature.splitlines(), "APK signature mismatch")
    badging = run(tools / "aapt", "dump", "badging", apk)
    # Before the paired version manifest Android used a platform-specific suffix.
    android_name = version + "+android.1" if tuple(map(int, version.split("."))) < (0, 3, 0) else version
    require(badging.startswith(f"package: name='app.moze.community.android' versionCode='{build}' versionName='{android_name}'") and
            "native-code: 'arm64-v8a'" in badging.splitlines(), "Android version/build or ABI mismatch")
    with zipfile.ZipFile(apk) as az, zipfile.ZipFile(mac) as mz:
        a = archive_js(az, "assets/app/dist-server/")
        m = archive_js(mz, "Moze.app/Contents/Resources/server/", mac=True)
        info = plistlib.loads(mz.read("Moze.app/Contents/Info.plist"))
        require(info["CFBundleIdentifier"] == "app.moze.community.macos" and info["CFBundleShortVersionString"] == version and
                info["CFBundleVersion"] == str(build), "Mac version/build mismatch")
        community_archives(az.namelist(), mz.namelist())
    android_hash = compare_runtime(a, root / "android/app/src/main/assets/app/dist-server")
    mac_hash = compare_runtime(m, root / "upstream/dist-server")
    differences = sorted(k for k in a if a[k] != m.get(k))
    require(a.keys() == m.keys() and set(differences) <= {"index.js", "server/browser-engine.js"},
            "unexpected cross-platform runtime difference")
    with tempfile.TemporaryDirectory(prefix="moze-verify-") as tmp:
        run("/usr/bin/ditto", "-x", "-k", mac, tmp)
        app = Path(tmp) / "Moze.app"
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
        details = run("/usr/bin/codesign", "--display", "--verbose=4", app)
        team = re.search(r"^TeamIdentifier=(.+)$", details, re.M)
        cdhash = re.search(r"^CDHash=([a-f0-9]+)$", details, re.M)
        require(cdhash, "Mac code signature digest missing")
    result = {"scope": "local-pair-only", "distributionVerified": False, "version": version, "build": build,
            "sha256": sums, "androidSignerSha256": signer[1], "macTeam": team[1] if team else None,
            "macCDHash": cdhash[1], "runtimeJsFiles": len(a), "androidSpecific": differences,
            "androidRuntimeSha256": android_hash, "macRuntimeSha256": mac_hash}
    # Keep historical candidates verifiable. 402+ must pass the same content
    # and upgrade-identity gates through both standalone and paired entry points.
    if tuple(map(int, version.split("."))) >= (0, 4, 2) or build >= 402:
        runtime = runpy.run_path(str(Path(__file__).with_name("release-runtime.py")))
        spec = runtime["PAIR"]["pair"](root)
        runtime["PAIR"]["signer_check"](spec, result)
        community = runpy.run_path(str(Path(__file__).with_name("community-runtime.py")))
        community["lock_for"](root)
        verified = community["check"](root, "both")
        community["audit_artifact"](apk)
        community["audit_artifact"](mac)
        result["verifiedContents"] = verified
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("version")
    parser.add_argument("build", type=int)
    parser.add_argument("--build-root", type=Path, default=Path(__file__).resolve().parents[2])
    args = parser.parse_args()
    try:
        print(json.dumps(verify(args.directory.resolve(), args.build_root.resolve(), args.version, args.build),
                         indent=2, sort_keys=True))
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, subprocess.CalledProcessError) as err:
        parser.exit(1, f"Candidate rejected: {err}\n")
