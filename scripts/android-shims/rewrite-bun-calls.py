#!/usr/bin/env python3
"""Rewrite the Bun-only call sites that survive OpenCode's Node bundle build.

Usage: rewrite-bun-calls.py <bundle.mjs>

Every replacement targets `globalThis.__omb.*`, which
`opencode-bun-compat.mjs` installs before the bundle is imported. `Bun.plugin`
is deliberately left alone: `ensurePluginRuntime()` checks `typeof Bun` and
must keep taking its Node (no Bun) path.
"""

import sys

REPLACEMENTS = [
    ("Bun.stdin.stream()", "globalThis.__omb.stdinStream()"),
    ("Bun.stdout.stream()", "globalThis.__omb.stdoutStream()"),
    ("Bun.stderr.stream()", "globalThis.__omb.stderrStream()"),
    ("Bun.file(", "globalThis.__omb.file("),
    ("Bun.write(", "globalThis.__omb.write("),
    ("Bun.which(", "globalThis.__omb.which("),
    ("Bun.sleep(", "globalThis.__omb.sleep("),
    ("Bun.resolveSync(", "globalThis.__omb.resolveSync("),
    ("new Bun.Glob(", "new globalThis.__omb.Glob("),
    ("Bun.Glob(", "globalThis.__omb.Glob("),
]

path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    source = handle.read()

if "globalThis.__omb.stdinStream()" in source:
    print(f"rewrite-bun-calls: {path} already rewritten")
    raise SystemExit(0)

counts = {}
for needle, replacement in REPLACEMENTS:
    found = source.count(needle)
    if found:
        counts[needle] = found
        source = source.replace(needle, replacement)

left = source.count("Bun.")
with open(path, "w", encoding="utf-8") as handle:
    handle.write(source)

print("rewrite-bun-calls: " + ", ".join(f"{k} x{v}" for k, v in counts.items()))
if left:
    print(f"rewrite-bun-calls: {left} 'Bun.' reference(s) left (plugin runtime / doc strings)")
