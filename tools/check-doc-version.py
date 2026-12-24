#!/usr/bin/env python3
"""Lightweight documentation version check.

Historical statements must be explicitly marked (for example "[历史]" or
"historical") to be exempt. The current release version and latest released
installer remain separate: this check only verifies the version this checkout
is developing.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HISTORY = re.compile(r"\[历史\]|\[historical\]|\bhistorical\b|历史记录", re.I)
OLD_CLAIM = re.compile(r"0\.[56]\.[0-9]+（[56][0-9]{2}）")


def main():
    pair = json.loads((ROOT / "android/release/pair.json").read_text())
    version, build = pair["version"], pair["build"]
    marker = f"{version}（{build}）"
    errors = []
    checked = []
    docs = [ROOT / "README.md"]
    build_doc = ROOT / "docs/BUILD.md"
    if build_doc.is_file():
        docs.append(build_doc)
    for path in docs:
        if not path.is_file():
            errors.append(f"missing document: {path.relative_to(ROOT)}")
            continue
        lines = path.read_text().splitlines()
        checked.append(str(path.relative_to(ROOT)))
        current = [line for line in lines if marker in line]
        if not current:
            errors.append(f"{path.relative_to(ROOT)} does not name current {marker}")
        for number, line in enumerate(lines, 1):
            if OLD_CLAIM.search(line) and marker not in line and not HISTORY.search(line):
                errors.append(
                    f"{path.relative_to(ROOT)}:{number} mentions an old version without a history marker")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    print(f"Documentation names current {marker} ({', '.join(checked)}); historical lines exempt only when marked.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
