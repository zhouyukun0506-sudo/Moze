#!/usr/bin/env python3
"""CI gate: reject bare empty Dart catch bodies (including `catch (_) {}`).

The Dart `empty_catches` lint ignores parameters named `_`, so this structural
scan enforces zero bare empty catch blocks across the Flutter module. Comment-only catches also have no executable statement and are flagged;
keep the explanatory comment and log through `mozeLog.warn` inside the body.
"""
from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
LIB = ROOT / "android" / "flutter_module" / "lib"


def mask_strings_and_comments(source: str) -> str:
    """Replace string/comment characters with spaces, preserving offsets/newlines."""
    chars = list(source)
    i, n = 0, len(source)
    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""
        if ch == "/" and nxt == "/":
            while i < n and source[i] != "\n":
                chars[i] = " "
                i += 1
            continue
        if ch == "/" and nxt == "*":
            chars[i] = chars[i + 1] = " "
            i += 2
            while i < n and not (source[i] == "*" and i + 1 < n and source[i + 1] == "/"):
                if source[i] != "\n":
                    chars[i] = " "
                i += 1
            if i < n:
                chars[i] = chars[i + 1] = " "
                i += 2
            continue
        if ch in ("r",) and i + 1 < n and source[i + 1] in ("'", '"'):
            i += 1
            ch = source[i]
        if ch in ("'", '"'):
            quote = ch
            triple = source[i : i + 3] == quote * 3
            delim = quote * (3 if triple else 1)
            end = i + len(delim)
            for k in range(i, end):
                chars[k] = " "
            i = end
            while i < n:
                if source[i] == "\\" and not source[i : i + 1] == "r":
                    if source[i] != "\n":
                        chars[i] = " "
                    if i + 1 < n and source[i + 1] != "\n":
                        chars[i + 1] = " "
                    i += 2
                    continue
                if source[i : i + len(delim)] == delim:
                    for k in range(i, i + len(delim)):
                        chars[k] = " "
                    i += len(delim)
                    break
                if source[i] != "\n":
                    chars[i] = " "
                i += 1
            continue
        i += 1
    return "".join(chars)


def find_empty_catches(source: str) -> list[int]:
    masked = mask_strings_and_comments(source)
    lines: list[int] = []
    for m in re.finditer(r"\bcatch\s*\(", masked):
        # Walk parameter list parentheses.
        p = m.end() - 1
        depth = 0
        while p < len(masked):
            if masked[p] == "(":
                depth += 1
            elif masked[p] == ")":
                depth -= 1
                if depth == 0:
                    p += 1
                    break
            p += 1
        while p < len(masked) and masked[p].isspace():
            p += 1
        if p >= len(masked) or masked[p] != "{":
            continue
        brace = 1
        p += 1
        body_start = p
        while p < len(masked) and brace > 0:
            if masked[p] == "{":
                brace += 1
            elif masked[p] == "}":
                brace -= 1
                if brace == 0:
                    break
            p += 1
        if brace == 0 and not masked[body_start:p].strip():
            lines.append(source.count("\n", 0, m.start()) + 1)
    return lines


def main() -> int:
    failures: list[str] = []
    for path in sorted(LIB.rglob("*.dart")):
        rel = path.relative_to(ROOT).as_posix()
        for line in find_empty_catches(path.read_text(encoding="utf-8")):
            failures.append(f"{rel}:{line}: empty catch block (log via mozeLog.warn)")
    if failures:
        print("\n".join(failures), file=sys.stderr)
        return 1
    print("No bare empty catch blocks in flutter_module/lib")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
