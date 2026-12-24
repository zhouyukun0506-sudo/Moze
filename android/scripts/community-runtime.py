#!/usr/bin/env python3
"""Fail-closed input and archive checks for the Community BYO release."""
import argparse
import hashlib
import json
import re
import posixpath
import os
import stat
import struct
import zipfile
import io
from pathlib import Path, PurePosixPath

PROFILE = "community-byo"
LOCK = "android/release/community-runtime-lock.json"
MODEL_EXTENSIONS = {".gguf", ".ggml", ".ggjt", ".safetensors"}
MODEL_MAGIC = {b"GGUF", b"ggml", b"ggmf", b"ggjt"}
NATIVE_NAMES = re.compile(r"(?i)^(?:(?:lib)?llama[-_]?server(?:\.so(?:\.\d+)*|\.dylib|\.dll|\.exe)?|lib(?:llama|ggml)(?:[-_][a-z0-9-]+)?\.(?:so(?:\.\d+)*|dylib|dll|a))$")
ANDROID_LIBS = frozenset({"libnode.so", "libmozepty.so", "libmozeexec.so"})
ANDROID_CORE_ASSETS = frozenset({
    "app/android-bootstrap.mjs", "app/dist/index.html", "app/dist-server/index.js",
    "app/dist-server/cloud/cloud-routes.mjs", "app/dist-server/cloud-manifest.json",
    "app/npm/bin/npm-cli.js", "app/npm/bin/npx-cli.js", "app/npm/package.json", "app/npm/LICENSE",
    "app/npm/moze-npm.cjs", "app/npm/moze-npx.cjs", "app/npm/terminal.rc",
    "harnesses/android-mcp/server.mjs", "cacert.pem",
})
OPTIONAL_ANDROID_NAMES = re.compile(r"(?i)^(?:lib(?:codex|dsh_cli|opencode_cli|claude|gemini|hermes|kimi)\.(?:so|dylib|a)|(?:codex|dsh|opencode|claude|gemini|hermes|kimi|grok|antigravity)(?:-cli|\.bin|\.exe)?)$")
MAC_NODE_SHA = {
    "node": "d23e520f5bcd497bdd0c6a6242356a4fd255abaceba7c3549727caacb936ddae",
    "LICENSE": "148eacf7863ef4329224a29398623077200a27194aa075569faf4a0a85566ca5",
}
PAIR = "android/release/pair.json"

def check_pair_reference(root):
    pair_path = root / PAIR
    require(pair_path.is_file() and not pair_path.is_symlink(), "missing Community release pair.json")
    pair = json.loads(pair_path.read_text())
    require(pair.get("runtimeLock") == "community-runtime-lock.json",
            "Community pair.json must reference community-runtime-lock.json, not daily runtime-lock.json")
    require(pair.get("schema") == 1 and type(pair.get("build")) is int,
            "invalid Community pair.json")
    return pair

DIRS = {
    "android": {
        "androidAssets": "android/app/src/main/assets",
        "androidJni": "android/app/src/main/jniLibs/arm64-v8a",
        "server": "staged/assets/app/dist-server",
    },
    "mac": {
        "server": "android/macos_host/macos/Runner/Resources/server",
        "companion": "android/macos_host/macos/Runner/Resources/companion",
        "macNode": "android/macos_host/macos/Runner/Resources/runtime",
    },
}
# Record all checked source classes in the Community lock. Generated mirrors/Flutter
# ephemeral files are not inputs to this source receipt; payloads are locked separately.
SOURCE_CLASSES = (
    "upstream/server", "upstream/shared", "upstream/src", "upstream/scripts", "upstream/packages",
    "upstream/companion", "upstream/electron", "upstream/connector", "upstream/package.json",
    "upstream/pnpm-lock.yaml", "upstream/pnpm-workspace.yaml", "upstream/tsconfig.server.json",
    "upstream/tsconfig.server.build.json", "upstream/vite.config.ts", "upstream/index.html",
    "upstream/rail.html", "upstream/public", "upstream/third_party",
    "upstream/LICENSE", "upstream/NOTICE", "upstream/LICENSING.md",
    "docs/upstream-notice-provenance.json",
    "android/app/src/main/java", "android/app/src/main/AndroidManifest.xml", "android/app/build.gradle.kts",
    "android/cloud", "android/scripts", "android/flutter_module/lib", "android/flutter_module/pubspec.yaml",
    "android/flutter_module/assets", "android/app/src/main/res",
    "android/flutter_module/pubspec.lock", "android/macos_host/lib", "android/macos_host/macos/Runner/Info.plist",
    "android/macos_host/macos/Runner/MozeFrontendBridge.swift", "android/macos_host/macos/Runner.xcodeproj/project.pbxproj",
    "android/macos_host/pubspec.lock", "scripts", "patches", "tools/runtime-locks", "tools/stage-community-macos-inputs.py", "docs/licenses",
)

def require(ok, message):
    if not ok: raise ValueError(message)

def filesystem_metadata(name):
    return name.casefold() in {".ds_store", "__macosx"} or name.startswith("._")


def check_name(entry):
    require(chr(92) not in entry, "archive entry is not POSIX relative")
    p = PurePosixPath(entry)
    require(not p.is_absolute() and ".." not in p.parts and bool(p.parts), "unsafe archive entry")
    require(not any(filesystem_metadata(x) for x in p.parts), "host filesystem metadata: "+entry)
    n = p.name.casefold()
    require(not any(x.casefold() == "enterprise" for x in p.parts), "private runtime directory: "+entry)
    require(not NATIVE_NAMES.search(n), "bundled local inference runtime: "+entry)
    require(p.suffix.casefold() not in MODEL_EXTENSIONS, "bundled model: "+entry)

def path_summary(root, *, allow_source_metadata=False):
    require(root.exists() and not root.is_symlink(), "missing or linked input: " + root.name)
    files = [root] if root.is_file() else sorted(root.rglob("*"))
    rows = {}
    for p in files:
        rel = p.name if root.is_file() else p.relative_to(root).as_posix()
        if allow_source_metadata and any(filesystem_metadata(x) for x in PurePosixPath(rel).parts):
            require(not p.is_symlink(), "linked metadata")
            continue
        check_name(rel)
        require(not p.is_symlink(), "linked Community input: " + rel)
        if p.is_dir():
            continue
        require(stat.S_ISREG(p.stat().st_mode), "non-regular Community input: " + rel)
        h = hashlib.sha256()
        with p.open("rb") as f:
            magic = f.read(4)
            require(magic not in MODEL_MAGIC, "bundled weights detected: " + rel)
            h.update(magic)
            for chunk in iter(lambda: f.read(1024**2), b""): h.update(chunk)
        rows[rel] = h.hexdigest()
    require(rows, "empty Community input: " + root.name)
    return rows

def summary(rows):
    return {"files": len(rows), "sha256": hashlib.sha256(json.dumps(rows,sort_keys=True).encode()).hexdigest()}

def source_hashes(root):
    return {x:summary(path_summary(root/x, allow_source_metadata=True)) for x in SOURCE_CLASSES}

def android_asset_scope(rel):
    parts = PurePosixPath(rel).parts
    if parts and parts[0] == "harnesses":
        require(len(parts) == 1 or parts[1] == "android-mcp", "optional Android CLI runtime: "+rel)


def android_archive_scope(rel):
    parts = PurePosixPath(rel).parts
    if parts[0] == "assets" and len(parts) > 1:
        android_asset_scope("/".join(parts[1:]))
    if parts[0] == "lib" and len(parts) >= 3:
        require(not OPTIONAL_ANDROID_NAMES.fullmatch(parts[-1]), "optional Android CLI executable: "+rel)
    for i, part in enumerate(parts[:-1]):
        if part == "node_modules" and i+2 < len(parts) and (parts[i+1],parts[i+2]) in {
            ("@openai","codex"), ("@deepseek-ai","dsh"), ("@anthropic-ai","claude-code"),
            ("@google","gemini-cli"),
        }:
            raise ValueError("optional Android CLI package: "+rel)
        if part == "node_modules" and parts[i+1] == "opencode-ai":
            raise ValueError("optional Android CLI package: "+rel)


def android_elf_file(f, interpreter=True):
    with f.open("rb") as io:
        header=io.read(64)
        require(len(header)==64 and header[:6]==b"\x7fELF\x02\x01", "not 64-bit little endian ELF: "+f.name)
        require(struct.unpack_from("<HH", header, 16)==(3,183), "not arm64 PIE ELF: "+f.name)
        phoff=struct.unpack_from("<Q", header, 32)[0]
        entsize,count=struct.unpack_from("<HH", header, 54)
        require(entsize==56 and 0<count<=128 and phoff+count*entsize<=f.stat().st_size,"invalid ELF program headers: "+f.name)
        io.seek(phoff)
        segments=[struct.unpack("<IIQQQQQQ",io.read(56)) for _ in range(count)]
        loads=[seg for seg in segments if seg[0]==1]
        require(loads and all(x[7]>=16384 and x[3]%16384==x[2]%16384 for x in loads), "ELF is not 16 KiB compatible: "+f.name)
        loaders=[seg for seg in segments if seg[0]==3]
        require(len(loaders)==int(interpreter),"unexpected ELF interpreter count: "+f.name)
        if interpreter:
            off,n=loaders[0][2],loaders[0][5]
            require(0<n<=100, "invalid ELF interpreter: "+f.name)
            io.seek(off)
            require(io.read(n)==b"/system/bin/linker64\0","not Android bionic ELF: "+f.name)


def summarize_platform(root, platform):
    got={}
    for group,path in DIRS[platform].items():
        files=path_summary(root/path)
        if group=="androidAssets":
            assets=root/path
            require(ANDROID_CORE_ASSETS <= set(files), "required Android core assets are missing")
            for name in files:
                android_archive_scope("assets/"+name)
            trust=root/"tools/runtime-locks/android-ca.json"
            trust_meta=json.loads(trust.read_text())
            require(files.get("cacert.pem")==trust_meta["sha256"] and
                    files.get("app/licenses/cacert-MPL-2.0.txt")==trust_meta["licenseSha256"] and
                    files.get("app/licenses/cacert-source.json")==hashlib.sha256(trust.read_bytes()).hexdigest(),
                    "Android CA bundle or MPL-2.0 text is not the pinned Community input")
            npm=json.loads((assets/"app/npm/package.json").read_text())
            require(npm.get("name")=="npm" and npm.get("version")=="11.19.1", "Android npm differs from the Node v24.22.3 source")
        if group=="androidJni":
            require(ANDROID_LIBS <= set(files) <= ANDROID_LIBS | {"libc++_shared.so"},
                    "Android core native ABI library set differs; optional APK executables are forbidden")
            for name in files:
                android_elf_file(root/path/name,interpreter=(name in ANDROID_LIBS))
        if group=="macNode":
            require(files==MAC_NODE_SHA, "Community Mac requires official standalone Node v26.4.0 and its LICENSE")
            require(os.access(root/path/"node",os.X_OK), "Community Node is not executable")
        if group=="server": require("index.js" in files, "missing rebuilt Community backend")
        if group=="companion": require("src/index.ts" in files, "missing audited Companion source")
        got[group]=summary(files)
    return got


def lock_for(root):
    p=root/LOCK
    require(p.is_file() and not p.is_symlink(),
            "no independently rebuilt community-runtime-lock.json; produce and audit fresh core inputs, not the daily lock")
    lock=json.loads(p.read_text())
    require(lock.get("schema")==2 and lock.get("profile")==PROFILE and
            lock.get("scope")=="unsigned-local-candidate" and lock.get("publishable") is False,
            "wrong Community core candidate lock schema or scope")
    return lock


def check(root, platform):
    chosen=tuple(DIRS) if platform=="both" else (platform,)
    lock=lock_for(root)
    check_pair_reference(root)
    require(lock.get("source")==source_hashes(root), "Community source drift; repeat independent public runtime build")
    for p in chosen:
        require(p in lock.get("platforms",{}),"this platform has no independent core input receipt: "+p)
        require(lock["platforms"][p]==summarize_platform(root,p), "Community payload hash mismatch: "+p)
    return {"profile":PROFILE,"verifiedInputs":list(chosen),"bundledLocalInference":False,
            "bundledAndroidOptionalCli":False,"publishable":False}


def record_candidate(root, platform, evidence_path):
    evidence=json.loads(evidence_path.read_text())
    require(evidence.get("platform")==platform and evidence.get("freshBuild") is True and evidence.get("publishable") is False,
            "an actual platform-specific fresh-build evidence record is required")
    got=summarize_platform(root,platform)
    require(evidence.get("expectedInputs")==got, "independent evidence does not match these exact core inputs")
    p=root/LOCK
    source=source_hashes(root)
    if p.exists() or p.is_symlink():
        lock=lock_for(root)
        require(lock.get("source")==source and platform not in lock.get("platforms",{}),
                "candidate already recorded or source changed; use a new isolated checkout")
    else:
        lock={"schema":2,"profile":PROFILE,"scope":"unsigned-local-candidate","publishable":False,
              "source":source,"platforms":{},"evidenceSha256":{}}
    lock["platforms"][platform]=got
    lock["evidenceSha256"][platform]=hashlib.sha256(evidence_path.read_bytes()).hexdigest()
    p.parent.mkdir(parents=True,exist_ok=True)
    tmp=p.with_suffix(".candidate-tmp")
    with tmp.open("x") as stream: stream.write(json.dumps(lock,sort_keys=True,indent=2)+"\n")
    tmp.replace(p)
    return check(root,platform)

def archive_check(z, depth=0, android_apk=False, mac_app_root=None):
    names=set()
    checked_links={}
    members={i.filename.rstrip("/") for i in z.infolist()}
    for item in z.infolist():
        require(item.filename not in names, "duplicate archive member")
        names.add(item.filename)
        check_name(item.filename)
        if android_apk: android_archive_scope(item.filename)
        mode=(item.external_attr >> 16) & 0o170000
        if mode==stat.S_IFLNK:
            require(mac_app_root is not None and item.filename.startswith(mac_app_root+"/Contents/Frameworks/"),
                    "link in Community archive: "+item.filename)
            require(0<item.file_size<=1024, "invalid framework link size")
            target=z.read(item).decode("utf-8")
            require(target and not target.startswith("/") and chr(92) not in target and chr(0) not in target,
                    "invalid framework link target")
            path=posixpath.normpath(posixpath.join(posixpath.dirname(item.filename),target))
            require(path.startswith(mac_app_root+"/Contents/Frameworks/"),"framework link escapes this bundle")
            checked_links[item.filename]=path
            continue
        if item.is_dir(): continue
        with z.open(item) as f:
            magic=f.read(4)
            require(magic not in MODEL_MAGIC, "bundled weights detected: "+item.filename)
            if magic==b"PK\x03\x04":
                require(depth < 2 and item.file_size<=64*1024**2,
                        "nested archive requires separate audit: "+item.filename)
                with zipfile.ZipFile(io.BytesIO(magic+f.read())) as child:
                    archive_check(child,depth+1,android_apk)
    for name,target in checked_links.items():
        seen={name}
        for _ in range(12):
            components=target.split("/")
            prefix=next(("/".join(components[:j]) for j in range(len(components),0,-1)
                         if "/".join(components[:j]) in checked_links), None)
            if prefix is None: break
            require(prefix not in seen,"cyclic framework link")
            seen.add(prefix)
            target=checked_links[prefix]+target[len(prefix):]
        else:
            raise ValueError("unresolved framework link chain")
        require(target in members or any(p.startswith(target+"/") for p in members), "dangling framework link")


"""
Actual archive and real output checks are separate from the input-lock guard.
Do not publish an output whose final exclusion audit failed.
"""
def directory_exclusion(root):
    require(root.is_dir() and not root.is_symlink(), "missing application product directory")
    for p in sorted(root.rglob("*")):
        rel=p.relative_to(root).as_posix()
        check_name(rel)
        if p.is_symlink():
            require(p.resolve(strict=True).is_relative_to(root.resolve()), "linked input escapes product: " + rel)
            continue
        if p.is_file():
            with p.open("rb") as f:
                require(f.read(4) not in MODEL_MAGIC, "bundled weights detected: " + rel)
    return {"profile":PROFILE,"checkedModelExclusion":root.name}


def audit_artifact(file):
    with zipfile.ZipFile(file) as archive:
        names=archive.namelist()
        mac_roots={n.split("/")[0] for n in names if n.endswith(".app/Contents/Info.plist") and n.count("/")==2}
        mac_root=next(iter(mac_roots)) if len(mac_roots)==1 and file.suffix.casefold()==".zip" else None
        archive_check(archive, android_apk=file.suffix.casefold()==".apk", mac_app_root=mac_root)
    return {"profile":PROFILE,"checkedModelExclusion":file.name}

if __name__ == "__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("action",choices=["check","evidence-summary","record-candidate","archive-exclusion","directory-exclusion"])
    p.add_argument("target")
    p.add_argument("--root", type=Path,default=Path(__file__).resolve().parents[2])
    p.add_argument("--evidence", type=Path)
    a=p.parse_args()
    try:
        if a.action=="check":
            require(a.target in {"android","mac","both"},"select android, mac or both")
            print(json.dumps(check(a.root.resolve(),a.target),sort_keys=True))
        elif a.action=="evidence-summary":
            require(a.target in DIRS, "select android or mac")
            print(json.dumps(summarize_platform(a.root.resolve(),a.target),sort_keys=True))
        elif a.action=="record-candidate":
            require(a.target in DIRS and a.evidence is not None, "choose one platform plus --evidence")
            print(json.dumps(record_candidate(a.root.resolve(),a.target,a.evidence),sort_keys=True))
        elif a.action=="archive-exclusion": print(json.dumps(audit_artifact(Path(a.target)),sort_keys=True))
        else: print(json.dumps(directory_exclusion(Path(a.target)),sort_keys=True))
    except (ValueError, KeyError, TypeError, OSError, zipfile.BadZipFile) as e:
        p.exit(1, f"Community Release blocked: {e}\n")
