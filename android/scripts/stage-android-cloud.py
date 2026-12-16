#!/usr/bin/env python3
"""Materialize the Android port of the MausBot Cloud account modules.

The Android app bundles the desktop's Cloud account code (the desktop keeps it in
Electron main; the phone has no Electron, so the bundled Node server serves it).
`upstream/dist-server/cloud/` does not exist upstream: the port has to be staged
next to the server's `index.js` after the upstream `dist-server` is copied.

The port is split in two, by provenance:

  * files copied verbatim from `upstream/electron/` (11 modules);
  * Android-only files tracked under `android/cloud/` (4 files: the HTTP route
    adapter, the safeStorage stand-in, the patched locale lookup and the
    filtered English locale strings).

`android/cloud/manifest.json` pins every output file: its relative path, its
origin (`upstream/electron/...` or `android-cloud/...`), its size and its
SHA-256. This script reads that manifest, verifies the sources byte-for-byte,
copies them to `<dist-server>/cloud/`, and writes a deterministic
`<dist-server>/cloud-manifest.json`. A missing source, a changed upstream file
or a modified port file fails the run; nothing is written until every source
has been verified.

Usage:
  stage-android-cloud.py [--dest DIR] [--check]
  stage-android-cloud.py --dest staged/assets/app/dist-server
  stage-android-cloud.py --dest staged/assets/app/dist-server --check

Default --dest is `<repo>/staged/assets/app/dist-server`. `--check` writes
nothing; it verifies that the destination `cloud/` tree and its
`cloud-manifest.json` match the tracked manifest.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import sys
import tempfile
from pathlib import Path

SCHEMA_VERSION = 1
FILE_MODE = 0o644
UPSTREAM_PREFIX = "upstream/"
ANDROID_CLOUD_PREFIX = "android-cloud/"

REPO_ROOT = Path(__file__).resolve().parents[2]
CLOUD_DIR = REPO_ROOT / "android" / "cloud"
MANIFEST_PATH = CLOUD_DIR / "manifest.json"
DEFAULT_DEST = REPO_ROOT / "staged" / "assets" / "app" / "dist-server"


class PortError(Exception):
    pass


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def safe_relative(value: str) -> Path:
    """A manifest path must stay inside the staged tree."""
    candidate = Path(value)
    if candidate.is_absolute() or not candidate.parts:
        raise PortError(f"unsafe manifest path: {value!r}")
    if any(part in ("", ".", "..") for part in candidate.parts):
        raise PortError(f"unsafe manifest path: {value!r}")
    return candidate


def load_manifest() -> tuple[dict, list[dict], str]:
    if not MANIFEST_PATH.is_file():
        raise PortError(f"missing tracked manifest: {MANIFEST_PATH}")
    raw = MANIFEST_PATH.read_bytes()
    try:
        document = json.loads(raw)
    except json.JSONDecodeError as error:
        raise PortError(f"{MANIFEST_PATH} is not valid JSON: {error}") from error
    if document.get("schemaVersion") != SCHEMA_VERSION:
        raise PortError(f"{MANIFEST_PATH}: unsupported schemaVersion {document.get('schemaVersion')!r}")
    files = document.get("files")
    if not isinstance(files, list) or not files:
        raise PortError(f"{MANIFEST_PATH}: 'files' must be a non-empty list")

    entries: list[dict] = []
    seen: set[str] = set()
    for item in files:
        if not isinstance(item, dict):
            raise PortError(f"{MANIFEST_PATH}: file entry is not an object")
        for key in ("path", "origin", "sha256", "size"):
            if key not in item:
                raise PortError(f"{MANIFEST_PATH}: file entry missing {key!r}: {item!r}")
        rel = safe_relative(str(item["path"])).as_posix()
        if rel in seen:
            raise PortError(f"{MANIFEST_PATH}: duplicate path {rel!r}")
        seen.add(rel)
        origin = str(item["origin"])
        if not (origin.startswith(UPSTREAM_PREFIX) or origin.startswith(ANDROID_CLOUD_PREFIX)):
            raise PortError(f"{MANIFEST_PATH}: {rel}: unsupported origin {origin!r}")
        digest = str(item["sha256"]).lower()
        if len(digest) != 64 or any(ch not in "0123456789abcdef" for ch in digest):
            raise PortError(f"{MANIFEST_PATH}: {rel}: malformed sha256 {item['sha256']!r}")
        if not isinstance(item["size"], int) or item["size"] < 0:
            raise PortError(f"{MANIFEST_PATH}: {rel}: malformed size {item['size']!r}")
        entries.append({"path": rel, "origin": origin, "sha256": digest, "size": item["size"]})

    entries.sort(key=lambda entry: entry["path"])
    if [entry["path"] for entry in entries] != [str(item["path"]) for item in files]:
        raise PortError(f"{MANIFEST_PATH}: entries must be sorted by path")
    return document, entries, hashlib.sha256(raw).hexdigest()


def source_for(origin: str) -> Path:
    if origin.startswith(UPSTREAM_PREFIX):
        return REPO_ROOT / origin
    return CLOUD_DIR / origin[len(ANDROID_CLOUD_PREFIX):]


def verify_sources(entries: list[dict]) -> list[str]:
    problems: list[str] = []
    for entry in entries:
        source = source_for(entry["origin"])
        if not source.is_file():
            problems.append(f"{entry['path']}: source missing: {source}")
            continue
        if source.is_symlink():
            problems.append(f"{entry['path']}: source is a symlink: {source}")
            continue
        actual_size = source.stat().st_size
        if actual_size != entry["size"]:
            problems.append(
                f"{entry['path']}: source size {actual_size} != manifest {entry['size']}: {source}"
            )
            continue
        actual_hash = sha256_file(source)
        if actual_hash != entry["sha256"]:
            problems.append(
                f"{entry['path']}: source sha256 {actual_hash} != manifest {entry['sha256']}: {source}"
            )
    return problems


def expected_cloud_manifest(entries: list[dict], manifest_sha: str) -> bytes:
    document = {
        "schemaVersion": SCHEMA_VERSION,
        "generatedBy": "android/scripts/stage-android-cloud.py",
        "sourceManifest": "android/cloud/manifest.json",
        "sourceManifestSha256": manifest_sha,
        "fileCount": len(entries),
        "totalBytes": sum(entry["size"] for entry in entries),
        "files": [
            {
                "path": entry["path"],
                "origin": entry["origin"],
                "sha256": entry["sha256"],
                "size": entry["size"],
            }
            for entry in entries
        ],
    }
    return (json.dumps(document, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


def destination_files(dest: Path) -> list[str]:
    cloud = dest / "cloud"
    if not cloud.is_dir():
        return []
    files: list[str] = []
    for path in cloud.rglob("*"):
        if path.is_symlink():
            files.append(path.relative_to(cloud).as_posix() + " (symlink)")
        elif path.is_file():
            files.append(path.relative_to(cloud).as_posix())
    return sorted(files)


def verify_destination(dest: Path, entries: list[dict], manifest_sha: str) -> list[str]:
    problems: list[str] = []
    cloud = dest / "cloud"
    if not cloud.is_dir():
        return [f"destination cloud directory missing: {cloud}"]

    expected = {entry["path"]: entry for entry in entries}
    for rel, entry in expected.items():
        path = cloud / rel
        if not path.is_file() or path.is_symlink():
            problems.append(f"{rel}: staged file missing: {path}")
            continue
        actual_size = path.stat().st_size
        if actual_size != entry["size"]:
            problems.append(f"{rel}: staged size {actual_size} != manifest {entry['size']}: {path}")
            continue
        actual_hash = sha256_file(path)
        if actual_hash != entry["sha256"]:
            problems.append(f"{rel}: staged sha256 {actual_hash} != manifest {entry['sha256']}: {path}")

    actual_files = destination_files(dest)
    unexpected = sorted(set(actual_files) - set(expected))
    if unexpected:
        problems.append(
            f"{cloud}: unexpected file(s) not in android/cloud/manifest.json: {', '.join(unexpected)}"
        )

    manifest_file = dest / "cloud-manifest.json"
    if not manifest_file.is_file():
        problems.append(f"missing staged manifest: {manifest_file}")
    else:
        actual_bytes = manifest_file.read_bytes()
        wanted_bytes = expected_cloud_manifest(entries, manifest_sha)
        if actual_bytes != wanted_bytes:
            problems.append(f"staged manifest does not match the tracked manifest: {manifest_file}")
    return problems


def stage(dest: Path, entries: list[dict], manifest_sha: str) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    staging_root = Path(tempfile.mkdtemp(prefix=".cloud-stage-", dir=dest))
    staging_cloud = staging_root / "cloud"
    staging_cloud.mkdir()
    try:
        for entry in entries:
            target = staging_cloud / entry["path"]
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source_for(entry["origin"]), target)
            os.chmod(target, FILE_MODE)
        manifest_tmp = staging_root / "cloud-manifest.json"
        manifest_tmp.write_bytes(expected_cloud_manifest(entries, manifest_sha))

        live_cloud = dest / "cloud"
        backup = dest / f".cloud-old-{os.getpid()}"
        if live_cloud.exists():
            os.replace(live_cloud, backup)
        try:
            os.replace(staging_cloud, live_cloud)
        except BaseException:
            if backup.exists():
                os.replace(backup, live_cloud)
            raise
        if backup.exists():
            shutil.rmtree(backup)
        os.replace(manifest_tmp, dest / "cloud-manifest.json")
    finally:
        shutil.rmtree(staging_root, ignore_errors=True)


def main() -> int:
    parser = argparse.ArgumentParser(description="Stage the tracked Android Cloud port into dist-server/cloud.")
    parser.add_argument(
        "--dest",
        type=Path,
        default=DEFAULT_DEST,
        help=f"dist-server directory to write cloud/ and cloud-manifest.json into (default: {DEFAULT_DEST})",
    )
    parser.add_argument("--check", action="store_true", help="verify sources and destination, write nothing")
    args = parser.parse_args()

    dest = args.dest.resolve()
    try:
        _document, entries, manifest_sha = load_manifest()
    except PortError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1

    problems = verify_sources(entries)
    if problems:
        for problem in problems:
            print(f"error: {problem}", file=sys.stderr)
        print(
            f"error: {len(problems)} of {len(entries)} tracked cloud source(s) do not match "
            f"android/cloud/manifest.json; refusing to stage",
            file=sys.stderr,
        )
        return 1

    if not args.check:
        try:
            stage(dest, entries, manifest_sha)
        except OSError as error:
            print(f"error: staging failed: {error}", file=sys.stderr)
            return 1

    problems = verify_destination(dest, entries, manifest_sha)
    if problems:
        for problem in problems:
            print(f"error: {problem}", file=sys.stderr)
        print(f"error: staged cloud at {dest / 'cloud'} is incomplete or does not match the manifest", file=sys.stderr)
        return 1

    total = sum(entry["size"] for entry in entries)
    print(
        f"android cloud: {'verified' if args.check else 'staged'} {len(entries)} files, "
        f"{total} bytes -> {dest / 'cloud'} (manifest {manifest_sha[:16]}…)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
