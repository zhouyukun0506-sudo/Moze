#!/usr/bin/env python3
"""Mount the MausBot Cloud account routes in the staged Android server bundle.

Android has no Electron main process or preload bridge, so the Cloud account feature
(the desktop's `electron/cloud-account.mjs`, exposed to its renderer as
`window.ogb.cloudAccount`) is served by the bundled Node server instead:

  * `cloud/` next to `index.js` holds the ported cloud account modules (ESM, plain Node);
  * `cloud/cloud-routes.mjs` exports `handleCloudRoute(...)`.

This script adds the one hook that calls it. The insertion is anchored to an exact code
fragment in the server request handler, right after the request auth gate and before the
workspace maintenance bookkeeping (so a long-lived state stream is not accounted as a
workspace request), and is idempotent. Run with --check to verify the staged tree without
writing.

The hook loads the handler lazily with a dynamic `import()`: if the `cloud/` files are
missing the server still starts, and the Cloud account routes answer 404 until they are
present (a broken optional feature must not take the whole server down).
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys

MARK = "/*omb-cloud-routes*/"
END = "/*omb-cloud-routes-end*/"
ANCHOR = (
    "if(await workspaceBackupRoutes(req,res,path9,auth)"
    "||cloudMoveRoutes(res,path9))return;"
)
# `url3`, `path9`, `method2` and `json3` are the request handler's minified locals in the
# staged bundle; the anchor above pins them. The handler is awaited twice on purpose: the
# first await resolves the import promise (once per process), the second calls the resolved
# handler (null when the module could not be loaded, which optional chaining passes over).
INSERT = (
    MARK
    + "if(!globalThis.__ombCloudHandler){"
    "globalThis.__ombCloudHandler=import(new URL(\"./cloud/cloud-routes.mjs\",import.meta.url).href)"
    ".then(module=>module.handleCloudRoute,error=>{"
    "console.error(\"[cloud] account routes could not load:\",error&&error.message||error);"
    "return null"
    "})}"
    "if(await(await globalThis.__ombCloudHandler)?.({"
    "req,res,url:url3,path:path9,method:method2,auth,json:json3"
    "}))return;"
    + END
)


def applied(text: str, anchor: str, insert: str) -> bool:
    return re.search(re.escape(anchor) + r"\s*" + re.escape(insert), text) is not None


def stale(text: str) -> bool:
    return MARK in text and END in text and not re.search(re.escape(INSERT), text)


def replace_stale(text: str) -> str:
    """A previous revision of the hook is replaced in place, never duplicated."""
    return re.sub(re.escape(MARK) + r".*?" + re.escape(END), lambda _match: INSERT, text, count=1, flags=re.DOTALL)


def patch_index(path: pathlib.Path) -> list[str]:
    text = path.read_text(encoding="utf-8")
    problems: list[str] = []
    if applied(text, ANCHOR, INSERT):
        return problems
    if stale(text):
        text = replace_stale(text)
    else:
        if ANCHOR not in text:
            problems.append(f"{path.name}: cloud routes anchor not found")
            return problems
        if MARK in text:
            problems.append(f"{path.name}: incomplete cloud routes hook (marker without end comment)")
            return problems
        text = text.replace(ANCHOR, ANCHOR + INSERT, 1)
    path.write_text(text, encoding="utf-8")
    return problems


def verify(path: pathlib.Path) -> list[str]:
    text = path.read_text(encoding="utf-8")
    missing: list[str] = []
    if not applied(text, ANCHOR, INSERT):
        if stale(text):
            missing.append(f"{path.name}: stale cloud routes hook still present")
        elif MARK in text:
            missing.append(f"{path.name}: incomplete cloud routes hook (marker without end comment)")
        elif ANCHOR not in text:
            missing.append(f"{path.name}: cloud routes anchor not found")
        else:
            missing.append(f"{path.name}: cloud routes hook missing")
    return missing


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("dist_server", help="staged/assets/app/dist-server")
    parser.add_argument("--check", action="store_true", help="verify only")
    args = parser.parse_args()

    root = pathlib.Path(args.dist_server)
    index = root / "index.js"
    routes = root / "cloud" / "cloud-routes.mjs"
    account = root / "cloud" / "cloud-account.mjs"
    if not index.is_file():
        print(f"error: missing {index}", file=sys.stderr)
        return 1

    problems: list[str] = []
    if not routes.is_file() or not account.is_file():
        problems.append(f"cloud modules missing under {root / 'cloud'}")
    if args.check:
        problems += verify(index)
    else:
        problems += patch_index(index)
        problems += verify(index)
    if problems:
        for problem in problems:
            print(f"error: {problem}", file=sys.stderr)
        return 1
    print(f"android cloud routes: {'verified' if args.check else 'patched'} index.js")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
