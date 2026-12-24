#!/usr/bin/env python3
"""Fail-closed check for the Community macOS AppIcon set.

The seven PNGs are rasterized from the approved in-repository Moze vector
source (upstream/public/app-icon.svg, byte-identical to the Flutter brand mark
android/flutter_module/assets/brand/moze_logo.svg). This script does not
rasterize; it verifies the vector identity, Contents.json entries, PNG chunk
integrity and exact pixel dimensions without third-party libraries.
"""
import hashlib
import json
import re
import struct
import sys
import zlib
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]
SOURCE_SHA256 = "4c156b96a989c10779d36a4e13752c1bec0bfb6733cf4b0b1fb96dd001863db9"
SIZES = (16, 32, 64, 128, 256, 512, 1024)


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    require(path.is_file() and not path.is_symlink(), "missing or linked file: " + str(path))
    return hashlib.sha256(path.read_bytes()).hexdigest()


def png_dimensions(path):
    require(path.is_file() and not path.is_symlink() and path.suffix == ".png", "not a PNG input: " + path.name)
    data = path.read_bytes()
    require(data[:8] == b"\x89PNG\r\n\x1a\n", "bad PNG signature: " + path.name)
    pos, chunks, header, idat = 8, [], None, []
    while pos < len(data):
        require(pos + 12 <= len(data), "truncated PNG chunk: " + path.name)
        length = struct.unpack(">I", data[pos:pos + 4])[0]
        kind = data[pos + 4:pos + 8]
        end = pos + 12 + length
        require(end <= len(data), "truncated PNG payload: " + path.name)
        payload = data[pos + 8:pos + 8 + length]
        crc = struct.unpack(">I", data[pos + 8 + length:end])[0]
        require(zlib.crc32(kind + payload) & 0xFFFFFFFF == crc, "PNG chunk CRC mismatch: " + path.name)
        chunks.append(kind)
        if kind == b"IHDR":
            require(header is None and length == 13 and not chunks[:-1], "invalid IHDR: " + path.name)
            header = struct.unpack(">IIBBBBB", payload)
        elif kind == b"IDAT":
            idat.append(payload)
        pos = end
        if kind == b"IEND":
            require(length == 0 and pos == len(data), "invalid IEND: " + path.name)
            break
    require(header is not None and chunks and chunks[0] == b"IHDR" and chunks[-1] == b"IEND",
            "missing PNG header or end: " + path.name)
    width, height, depth, color, compression, filtering, interlace = header
    require(width > 0 and height > 0 and depth == 8 and color in (2, 6) and compression == 0
            and filtering == 0 and interlace == 0 and idat, "unsupported PNG layout: " + path.name)
    channels = 3 if color == 2 else 4
    raw = zlib.decompress(b"".join(idat))
    require(len(raw) == height * (1 + width * channels), "PNG pixel data length mismatch: " + path.name)
    return width, height


def check(root):
    root = Path(root)
    iconset = root / "android/macos_host/macos/Runner/Assets.xcassets/AppIcon.appiconset"
    source = root / "upstream/public/app-icon.svg"
    flutter_mark = root / "android/flutter_module/assets/brand/moze_logo.svg"
    require(digest(source) == SOURCE_SHA256, "approved Moze vector source changed")
    require(digest(flutter_mark) == SOURCE_SHA256 and source.read_bytes() == flutter_mark.read_bytes(),
            "Moze vector source differs from the Flutter brand mark")
    require(iconset.is_dir() and not iconset.is_symlink(), "missing AppIcon.appiconset")
    manifest_path = iconset / "Contents.json"
    require(manifest_path.is_file() and not manifest_path.is_symlink(), "missing Contents.json")
    manifest = json.loads(manifest_path.read_text())
    require(manifest.get("info") == {"version": 1, "author": "xcode"}, "unexpected Contents.json info")
    entries = manifest.get("images")
    require(isinstance(entries, list) and len(entries) == 10, "expected ten macOS AppIcon slots")
    referenced, expected, rows = set(), set(), []
    for entry in entries:
        require(set(entry) == {"size", "idiom", "filename", "scale"}, "unexpected Contents.json slot")
        require(entry["idiom"] == "mac", "non-mac AppIcon slot")
        size = re.fullmatch(r"(\d+)x(\d+)", entry["size"])
        scale = re.fullmatch(r"([12])x", entry["scale"])
        require(size and size[1] == size[2] and scale, "invalid size or scale: " + entry["filename"])
        pixels = int(size[1]) * int(scale[1])
        filename = entry["filename"]
        require(re.fullmatch(r"app_icon_(\d+)\.png", filename) and
                PurePosixPath(filename).name == filename, "unexpected icon filename: " + filename)
        require(int(filename.split("_")[-1].split(".")[0]) == pixels, "filename does not match size*scale: " + filename)
        referenced.add(filename)
        expected.add(pixels)
        got = png_dimensions(iconset / filename)
        require(got == (pixels, pixels), "PNG dimensions mismatch: " + filename)
        rows.append((filename, got[0], got[1], entry["size"], entry["scale"]))
    actual = {p.name for p in iconset.iterdir() if p.name != "Contents.json"}
    require(actual == referenced, "AppIcon files differ from Contents.json references")
    require(expected == set(SIZES) and len(referenced) == len(SIZES), "required icon sizes are incomplete")
    return rows


def main():
    rows = check(ROOT)
    for filename, width, height, size, scale in rows:
        print(f"OK {filename} {width}x{height} ({size}@{scale})")
    print("Approved Moze vector source:", SOURCE_SHA256)
    print("Verified", len(rows), "slots across", len({row[0] for row in rows}), "PNG files.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, zlib.error) as error:
        sys.exit("Community macOS icons blocked: " + str(error))
