"""Read-only local release evidence. Does not build, sign, install or publish."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[2]
VERIFY = runpy.run_path(str(Path(__file__).with_name("verify-local-candidate.py")))
require = VERIFY["require"]
# Deliberately omit machine configuration, signing material, generated resources and caches.
# Hash only declared input classes. Record the monorepo state and dirty flag.
INPUTS = {
    "android": ("app/build.gradle.kts", "app/src/main/AndroidManifest.xml", "app/src/main/java",
                "app/src/main/res", "app/src/main/assets/moze-fork.json", "app/src/main/assets/ogb-shim.js",
                "gradle/wrapper", "build.gradle.kts", "settings.gradle.kts", "flutter_module/lib",
                "flutter_module/assets", "flutter_module/test", "flutter_module/pubspec.yaml", "flutter_module/pubspec.lock",
                "macos_host/lib", "macos_host/pubspec.yaml", "macos_host/pubspec.lock",
                "macos_host/macos/Runner", "macos_host/macos/Runner.xcodeproj/project.pbxproj",
                "release/pair.json", "scripts", "cloud"),
    "upstream": ("package.json", "pnpm-lock.yaml", "tsconfig.server.build.json", "tsconfig.server.json",
                 "server", "shared", "packages", "src", "scripts", "connector", "companion", "electron"),
    "scripts": (".",),
}
IGNORE = {".git", ".dart_tool", ".gradle", "build", "dist-server", "node_modules", "__pycache__", ".DS_Store",
          "Resources", "ephemeral", "local.properties", "xcuserdata"}
EXCLUDED_EXT = {".pem", ".p12", ".jks", ".key", ".keystore", ".log", ".pyc"}
APPROVED_COMPANION_OVERLAYS = {
    "companion-overlay-500.json",
    "companion-overlay-501.json",
    "companion-overlay-503.json",
    "companion-overlay-504.json",
    "companion-overlay-505.json",
    "companion-overlay-506.json",
    "companion-overlay-507.json",
    "companion-overlay-508.json",
    "companion-overlay-509.json",
    "companion-overlay-600.json",
    "companion-overlay-601.json",
    "companion-overlay-602.json",
    "companion-overlay-700.json",
    "companion-overlay-800.json",
    "companion-overlay-801.json",
    "companion-overlay-802.json",
    "companion-overlay-803.json",
    "companion-overlay-804.json",
    "companion-overlay-805.json",
    "companion-overlay-1000.json",
}


def version(value):
    require(isinstance(value, str) and re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", value),
            "invalid version")
    return tuple(map(int, value.split(".")))


def pair(root):
    android = root / "android"
    spec = json.loads((android / "release/pair.json").read_text())
    previous, label, build = spec["previousLocalPair"], spec["version"], spec["build"]
    require(spec["schema"] == 1 and version(label) > version(previous["version"]) and
            type(build) is int and type(previous["build"]) is int and 0 < previous["build"] < build <= 2100000000,
            "version or build did not advance")
    if version(label) >= (0, 4, 2):
        fix = spec.get("previousAndroidHotfix", {})
        require(spec.get("runtimeLock") in {"runtime-lock.json", "community-runtime-lock.json"} and
                type(fix.get("build")) is int and 0 < fix["build"] < build and
                version(fix.get("version")) < version(label) and
                ((version(fix["version"]) < version(previous["version"])) ==
                 (fix["build"] < previous["build"])) and
                ((version(fix["version"]) > version(previous["version"])) ==
                 (fix["build"] > previous["build"])) and
                re.fullmatch(r"[a-f0-9]{64}", fix.get("apkSha256", "")),
                "release must advance past the last Android hotfix and the previous pair")
    gradle = (android / "app/build.gradle.kts").read_text()
    mac = (android / "macos_host/pubspec.yaml").read_text()
    require(re.findall(r'(?m)^\s*versionName\s*=\s*"([^"]+)"\s*$', gradle) == [label] and
            re.findall(r'(?m)^\s*versionCode\s*=\s*(\d+)\s*$', gradle) == [str(build)] and
            re.findall(r'(?m)^version:\s*([^\s]+)\s*$', mac) == [f"{label}+{build}"],
            "Gradle / pubspec version does not match android/release/pair.json")
    return spec


def repository(folder, allow_dirty):
    def git(*args):
        return subprocess.check_output(["git", "--no-optional-locks", "-C", folder, *args], text=True).strip()
    require(Path(git("rev-parse", "--show-toplevel")).resolve() == folder.resolve(), "expected a repository root")
    dirty = bool(git("status", "--porcelain", "--untracked-files=normal"))
    require(allow_dirty or not dirty, folder.name + " tree is dirty; use a clean checkout or explicitly --allow-dirty for a local trial")
    return {"commit": git("rev-parse", "HEAD"), "headTree": git("rev-parse", "HEAD^{tree}"), "dirty": dirty}


def selected_files(source):
    if source.is_file():
        yield source
        return
    require(source.is_dir() and not source.is_symlink(), "required input directory missing: " + source.name)
    for base, dirs, files in os.walk(source, onerror=lambda e: require(False, str(e))):
        dirs[:] = sorted(x for x in dirs if x not in IGNORE and not x.startswith(".env"))
        require(not any((Path(base) / x).is_symlink() for x in dirs), "unexpected input directory symlink")
        for name in sorted(files):
            if name not in IGNORE and not name.startswith((".env", "._")) and Path(name).suffix not in EXCLUDED_EXT:
                yield Path(base) / name


def declared_inputs(root, parts=None):
    inputs = dict(INPUTS)
    if parts is None and (root / "android/release" / pair(root).get("runtimeLock", "runtime-lock.json")).is_file():
        # Historical checkouts retain their original fingerprint schema.
        inputs["android"] += ("release/" + pair(root)["runtimeLock"], "gradlew", "gradle.properties",
                              "app/proguard-rules.pro", "flutter_module/analysis_options.yaml",
                              "flutter_module/.metadata", "macos_host/.metadata", "macos_host/analysis_options.yaml",
                              "macos_host/test", "macos_host/macos/Runner.xcodeproj/xcshareddata",
                              "macos_host/macos/Runner.xcworkspace", "macos_host/macos/Flutter", "macos_host/macos/RunnerTests")
        inputs["upstream"] += ("announcements", "tsconfig.json", "tsconfig.companion.build.json",
                               "pnpm-workspace.yaml", "vite.config.ts")
    if parts is None and pair(root).get("companionOverlay"):
        overlay = pair(root)["companionOverlay"]
        require(overlay in APPROVED_COMPANION_OVERLAYS, "unrecognised Companion overlay")
        inputs["android"] += ("release/" + overlay,)
    if parts is None and (root / "android/release" / pair(root).get("runtimeLock", "runtime-lock.json")).is_file():
        inputs['upstream'] += ('index.html', 'rail.html', 'public', 'LICENSE', 'NOTICE', 'LICENSING.md', 'third_party')
        inputs['patches'] = ('.',)
        inputs['android'] += ('flutter_module/tool/design_gallery.dart', 'app/src/main/assets/fonts')
    # The optional local UI trial vendors its licensed visual layer and shader.
    # Record those sources without changing the historical 406 fingerprint.
    if (root / "android/flutter_module/fl_style/pubspec.yaml").is_file() and (
            parts is None or "android" in parts):
        inputs["android"] += ("flutter_module/fl_style", "flutter_module/shaders")
    return {k: v for k, v in inputs.items() if parts is None or k in parts}


def fingerprint(root, parts=None, *, pinned_originals=None):
    result = {}
    for part, paths in declared_inputs(root, parts).items():
        h, count = hashlib.sha256(), 0
        for prefix in paths:
            for file in selected_files(root / part / prefix):
                require(file.is_file() and not file.is_symlink() and file.resolve().is_relative_to(root.resolve()),
                        "non-regular or external source input")
                relative = file.relative_to(root).as_posix()
                data = [relative, bool(file.stat().st_mode & 0o111), VERIFY["file_digest"](file)]
                if pinned_originals and relative in pinned_originals:
                    digest_before = pinned_originals[relative]
                    if digest_before is None:
                        continue
                    data[2] = digest_before
                h.update(json.dumps(data).encode() + b"\n")
                count += 1
        require(count, "empty input set: " + part)
        result[part] = {"files": count, "sha256": h.hexdigest()}
    return result


def snapshot(source, allow_dirty):
    repos = {"Moze": repository(source, allow_dirty)}
    return {"manifest": pair(source), "repositories": repos, "inputs": fingerprint(source),
            "dirtyTrial": any(repo["dirty"] for repo in repos.values()), "schema": 1}


def check_build(saved, root):
    require(saved["schema"] == 1 and saved["manifest"] == pair(root), "pair changed after snapshot")
    require(saved["inputs"] == fingerprint(root), "source or lockfile drift in build copy")


def signer_check(spec, report):
    prev = spec["previousLocalPair"]
    require((report["version"], report["build"]) == (spec["version"], spec["build"]), "pair metadata mismatch")
    signer = prev.get("androidSignerSha256") or os.environ.get("MOZE_ANDROID_SIGNER_SHA256")
    team = prev.get("macTeam") or os.environ.get("MOZE_MAC_TEAM")
    require(signer and team, "Set MOZE_ANDROID_SIGNER_SHA256 and MOZE_MAC_TEAM to the expected signing identities")
    require(report["androidSignerSha256"] == signer and
            report["macTeam"] == team and report["macTeam"] not in (None, "", "not set"),
            "local upgrade identity changed; refuse automatic acceptance")


def sizes(directory, names):
    result = {}
    for name in names:
        with zipfile.ZipFile(directory / name) as z:
            entries = z.infolist()
            result[name] = {"archiveBytes": (directory / name).stat().st_size,
                            "expandedBytes": sum(entry.file_size for entry in entries),
                            "largestCompressedBytes": max(entry.compress_size for entry in entries)}
    return result


def compare(a, b):
    require(a["snapshot"] == b["snapshot"] and a["snapshot"]["dirtyTrial"] is False,
            "repeat check requires the same clean input snapshot")
    l, r = a["artifacts"], b["artifacts"]
    signer_check(a["snapshot"]["manifest"], l)
    signer_check(b["snapshot"]["manifest"], r)
    for key in ("version", "build", "androidRuntimeSha256", "macRuntimeSha256", "runtimeJsFiles",
                "androidSignerSha256", "macTeam", "androidSpecific"):
        require(l[key] == r[key], "repeat build mismatch: " + key)
    return {"sameDeclaredInputsAndJs": True, "archivesByteIdentical": l["sha256"] == r["sha256"],
            "distributionVerified": False}


def probe_mac(directory, spec, report):
    import tempfile
    import plistlib
    v = spec["version"]
    filename = f"Moze-{v}-macOS-arm64.zip"
    archive = directory / filename
    require(VERIFY["file_digest"](archive) == report["sha256"][filename], "changed candidate before probe")
    with tempfile.TemporaryDirectory(prefix="moze-boot-") as tmp:
        path = Path(tmp)
        VERIFY["run"]("/usr/bin/ditto", "-x", "-k", archive, path)
        app = path / "Moze.app"
        VERIFY["run"]("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
        details = VERIFY["run"]("/usr/bin/codesign", "--display", "--verbose=4", app)
        require(f"CDHash={report['macCDHash']}" in details, "changed probe identity")
        info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        require(info.get("MozeBuildProbeVersion") == 1 and info["CFBundleExecutable"] == "Moze",
                "candidate has no isolated probe; refusing ordinary launch")
        env = {"HOME": tmp, "CFFIXED_USER_HOME": tmp, "TMPDIR": tmp, "PATH": "/usr/bin:/bin"}
        def launch(name, *args):
            exe = app / "Contents/MacOS" / name
            require(exe.is_file() and not exe.is_symlink() and exe.resolve().is_relative_to(app.resolve()),
                    "invalid candidate executable")
            return subprocess.check_output([exe, *args], text=True, env=env, cwd=tmp, timeout=20).strip()
        expected = f"moze-build-v1 app.moze.community.macos {v} {spec['build']}"
        actual = launch("Moze", "--moze-build-probe-v1")
        require(actual == expected, "running candidate version mismatch")
        node = launch("moze-node", "-e", "console.log(process.version)")
        require(re.fullmatch(r"v\d+\.\d+\.\d+", node), "candidate node bootstrap failed")
        return {"entry": actual, "node": node, "fullGuiOrPersonalWorkspace": False}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True, dest="mode")
    pre = commands.add_parser("snapshot")
    pre.add_argument("--source-root", type=Path, default=ROOT)
    pre.add_argument("--allow-dirty", action="store_true")
    check = commands.add_parser("check")
    check.add_argument("snapshot", type=Path)
    check.add_argument("--build-root", type=Path, default=ROOT)
    post = commands.add_parser("verify")
    post.add_argument("snapshot", type=Path)
    post.add_argument("directory", type=Path)
    post.add_argument("--build-root", type=Path, default=ROOT)
    post.add_argument("--probe-mac", action="store_true",
                      help="Launch only the signed candidate build-info path and its Node runtime, without UI or user data.")
    both = commands.add_parser("compare")
    both.add_argument("first", type=Path)
    both.add_argument("second", type=Path)
    args = parser.parse_args()
    try:
        if args.mode == "snapshot":
            result = snapshot(args.source_root.resolve(), args.allow_dirty)
        elif args.mode == "compare":
            result = compare(json.loads(args.first.read_text()), json.loads(args.second.read_text()))
        else:
            saved = json.loads(args.snapshot.read_text())
            root = args.build_root.resolve()
            check_build(saved, root)
            result = {"matchingDeclaredInputs": True, "dirtyTrial": saved["dirtyTrial"]}
            if args.mode == "verify":
                spec = saved["manifest"]
                report = VERIFY["verify"](args.directory.resolve(), root, spec["version"], spec["build"])
                signer_check(spec, report)
                result = {"snapshot": saved, "artifacts": report, "size": sizes(args.directory, report["sha256"])}
                if args.probe_mac:
                    result["candidateProbe"] = probe_mac(args.directory.resolve(), spec, report)
        print(json.dumps(result, indent=2, sort_keys=True))
    except (KeyError, ValueError, TypeError, OSError, subprocess.CalledProcessError, zipfile.BadZipFile) as err:
        parser.exit(1, f"Paired release rejected: {err}\n")


if __name__ == "__main__":
    main()
