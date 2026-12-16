#!/usr/bin/env python3
"""Apply OpenMausBot Android server patches to staged dist-server bundles.

The Android app has no desktop Chrome, no agent-browser binary and no npm. The
staged server must therefore:

  * report the built-in browser as unavailable and not installable, so the UI
    never offers (or starts) a download;
  * skip restoring desktop Chrome logins, so a chat turn never fails with
    "Could not safely prepare saved browser logins";
  * refuse an agent-browser install outright, even if an old client asks;
  * never offer the desktop `codex update` command;
  * teach the model the phone's visible in-app browser (the short browser_*
    tools) next to the off-screen browser (android_web_*) and the phone itself
    (android_* tools).

Every edit is anchored to an exact code fragment and is idempotent. Run with
--check to verify the staged tree without writing.
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys

MARK = "/*omb-android-guard*/"
ANDROID = '(process.env.OMB_ANDROID_APP==="1"||process.env.OMB_ANDROID==="1")'
ANDROID_SPACED = '(process.env.OMB_ANDROID_APP === "1" || process.env.OMB_ANDROID === "1")'
BROWSER_REASON = (
    "Browser tools are not available in this Android app; the phone's built-in "
    "browser is reachable through the android_web_* tools, and the phone itself "
    "through the android_* tools."
)
# Previous milestone's reason text; existing staged trees carry it inside the
# already-applied guards and are migrated to BROWSER_REASON on the next run.
BROWSER_REASON_PREV = (
    "Browser tools are not available in the Android app. Use the phone's own apps, "
    "or pair a computer with a desktop browser."
)
# Milestone 13: ChatGPT-style Intelligence UI teaching for every engine that
# runs on the phone (Codex, OpenCode, dsh). Compact on purpose: the widget
# schema lives in skills/intelligence-ui/SKILL.md and the phone tools in the
# workspace AGENTS.md, so the prompt only teaches the contract and when to use
# it, and never repeats the kind/key lists those two surfaces already document.
# ASCII-only; the "How to reply" section stays lean.
IUI_TEACH = (
    " On this Android phone a reply can carry an interactive Intelligence UI"
    " widget: a fenced code block tagged intelligence-ui holding compact JSON"
    ' {"type":"intelligence-ui","kind":"...","title":"..."}.'
    " Use one whenever the person explores math or physics, visualizes data,"
    " compares options, works a calculation or studies with questions, right"
    " after a short explanation. The widget kinds and their keys are in"
    " skills/intelligence-ui/SKILL.md; this workspace's AGENTS.md documents"
    " the phone's own tools (accessibility UI control, built-in browser, virtual"
    " display, files, notifications, speech, clipboard, share)."
    " Widgets are offline: valid JSON, no external URLs."
)
# The earlier revision of the same paragraph (enumerated every widget kind and
# phone tool). Replaced in place on an already-patched tree, never duplicated.
IUI_TEACH_OLD = (
    " On this Android phone you can answer with an interactive Intelligence UI"
    " widget: a fenced code block tagged intelligence-ui holding compact JSON"
    " {\"type\":\"intelligence-ui\",\"kind\":\"...\",\"title\":\"...\"}."
    " kind is one of: math-explorer (sliders, readouts, plot"
    ' {mode:"complex-polar"|"cartesian"|"geometry", curves}), calculator'
    " (inputs, readouts), chart (bar|line|area|donut, series), quiz (questions"
    " with options), cards or comparison (cards, filters), or html (self-contained"
    " markup). Use one whenever the person explores math or physics, visualizes"
    " data, compares options, works a calculation, or studies with questions,"
    " right after a short explanation. Use only the keys shown (sliders,"
    " readouts, plot, series, questions, options, cards, filters, points); valid"
    " JSON, no external URLs, widgets run offline. The phone answers honestly:"
    " android_ui_sequence, android_ui_scroll_find and android_ui_wait drive its"
    " apps, android_web_open/state/act/takeover browse, android_vdisplay_* run a"
    " virtual display, android_files_* organize files."
)
# The whole declaration, escaped exactly as a single-quoted JS literal, so a tree
# whose copy has the older text can be migrated without re-quoting it.
IUI_TEACH_DECL = f"var IUI_TEACH={IUI_TEACH!r}"
IUI_TEACH_DECL_OLD = f"var IUI_TEACH={IUI_TEACH_OLD!r}"
IUI_ANCHOR = "function replyHabitsPrompt(publish){"
# The frequency of Intelligence UI use is a user setting (Settings -> AI):
#   always | often | auto | off. The prompt is rebuilt per turn so a change
#   applies to the next reply without restarting the server. config.json is
#   read once per file version (mtime + size), never re-parsed per build.
IUI_CFG_HELPER = (
    "function ombIuiCfg(){try{var fs=process.getBuiltinModule(\"fs\");"
    "var p=(process.env.OMB_DATA_DIR||\"\")+\"/config.json\";"
    "var st=fs.statSync(p);var key=st.mtimeMs+\":\"+st.size,hit=globalThis.__ombIuiCfg;"
    "if(hit&&hit.key===key)return hit.value;"
    "var value=JSON.parse(fs.readFileSync(p,\"utf8\"));"
    "return globalThis.__ombIuiCfg={key:key,value:value},value}catch(e){return null}}"
    "function ombIuiFreq(){var c=ombIuiCfg(),"
    "f=String((c&&c.ui||{}).iuiFrequency||\"always\");"
    "return [\"always\",\"often\",\"auto\",\"off\"].indexOf(f)>=0?f:\"always\"}"
)
# The helper before the cache: replaced in place on an already-patched tree.
IUI_CFG_HELPER_OLD = (
    "function ombIuiFreq(){try{var fs=process.getBuiltinModule(\"fs\");"
    "var p=(process.env.OMB_DATA_DIR||\"\")+\"/config.json\";"
    "var c=JSON.parse(fs.readFileSync(p,\"utf8\"));var f=String(((c.ui||{}).iuiFrequency)||\"always\");"
    "return [\"always\",\"often\",\"auto\",\"off\"].indexOf(f)>=0?f:\"always\"}catch(e){return \"always\"}}"
)
IUI_TEACH_FN = (
    "function ombIuiTeach(){var f=ombIuiFreq();if(f===\"off\")return \"\";"
    "if(f===\"always\")return IUI_TEACH+(\" Every reply must include at least one Intelligence UI"
    " widget that fits the answer, even a single-card one; keep prose to a one-sentence"
    " lead-in and put the widget(s) straight after it.\");"
    "if(f===\"often\")return IUI_TEACH+(\" Most replies should include a widget whenever there"
    " are numbers, choices, steps, comparisons or anything visual.\");"
    "return IUI_TEACH}"
)
IUI_FREQ_ANCHOR = "function replyHabitsPrompt(publish){"
# Browser teaching: the phone's visible in-app browser (the browser_* tools)
# next to the existing off-screen browser (android_web_*). Compact: the full
# contract lives in skills/android-browser/SKILL.md and the workspace
# AGENTS.md, so the prompt points at that skill and teaches when to use which
# browser. It also names the open targets (window/split) so the model can
# choose where the person sees the page. ASCII-only, under 600 bytes so every
# turn stays cheap.
BROWSER_TEACH = (
    " On this Android phone the person can SEE a real in-app browser: "
    "browser_open shows a site (target auto|window|split), browser_state reads "
    "url/title/tabs and can save a screenshot path, browser_navigate/back/"
    "tab_new/tab_close/find/close drive it. Prefer these whenever the person "
    "should see the page; android_web_* stays for invisible automation. Full "
    "contract: skills/android-browser/SKILL.md. Never say browser tools are "
    "unavailable."
)
# The previous revision still named the bridge tools (android_browser_*); a
# staged tree carrying it is migrated in place, never duplicated.
BROWSER_TEACH_OLD = (
    " On this Android phone the person can SEE a real browser window: "
    "android_browser_open shows a site in the multi-tab in-app browser (target "
    "curtain puts it in the chat pane, window fullscreen), android_browser_state "
    "reads url/title/tabs (screenshot: true saves a PNG path), "
    "android_browser_act navigates, switches tabs, finds, shares, zooms and sets "
    "the user agent. Each bot has its own browser profile. Use these when the "
    "person should see the site; android_web_* stays for off-screen automation. "
    "Full contract: skills/android-browser/SKILL.md. Never say browser tools are "
    "unavailable."
)
# The revision before the skill pointer existed; also migrated in place.
BROWSER_TEACH_OLD2 = (
    " On this Android phone the person can SEE a real browser window: "
    "android_browser_open shows a site in the multi-tab in-app browser, "
    "android_browser_state reads its url/title/tabs (screenshot: true saves a "
    "PNG path), android_browser_act navigates and switches tabs, finds in "
    "page, shares, zooms and sets a desktop or mobile user agent. Each bot has "
    "its own browser profile. Use those when the person should see the site; "
    "android_web_* stays for off-screen automation. Never say browser tools "
    "are unavailable: they are on this phone."
)
BROWSER_TEACH_DECL = f"var BROWSER_TEACH={BROWSER_TEACH!r}"
BROWSER_TEACH_DECL_OLD = f"var BROWSER_TEACH={BROWSER_TEACH_OLD!r}"
BROWSER_TEACH_DECL_OLD2 = f"var BROWSER_TEACH={BROWSER_TEACH_OLD2!r}"

IUI_GUARD = (
    f"{MARK}if({ANDROID})"
    "return REPLY_HABITS_PROMPT+(publish?PUBLISH_HABIT:\"\")+BROWSER_TEACH+ombIuiTeach();"
)
# The same guard before browser teaching; migrated in place, never duplicated.
IUI_GUARD_PREV = (
    f"{MARK}if({ANDROID})"
    "return REPLY_HABITS_PROMPT+(publish?PUBLISH_HABIT:\"\")+ombIuiTeach();"
)
IUI_GUARD_OLD = (
    f"{MARK}if({ANDROID})"
    "return REPLY_HABITS_PROMPT+(publish?PUBLISH_HABIT:\"\")+IUI_TEACH;"
)
# Lets the stored/patch config schemas accept the UI section.
SCHEMA_ANCHOR = "}),appConfigPatchSchema="
# The PUT body is validated by appConfigPatchSchema (a separate definition), so
# the same ui section must be added there or /api/config rejects it.
PATCH_SCHEMA_ANCHOR = "imageGen:imageGenPatchSchema.optional()})"
PATCH_SCHEMA_INSERT = (
    PATCH_SCHEMA_ANCHOR
    + ".extend({ui:external_exports.object({iuiFrequency:"
    "external_exports.enum([\"always\",\"often\",\"auto\",\"off\"]).optional()})"
    ".optional()})"
)
SCHEMA_INSERT = (
    "}).extend({ui:external_exports.object({iuiFrequency:"
    "external_exports.enum([\"always\",\"often\",\"auto\",\"off\"]).optional()})"
    ".optional()}),appConfigPatchSchema="
)



def status_guard(check: str) -> str:
    return (
        f"{MARK}if({check})return{{kind:\"unavailable\",reason:{BROWSER_REASON!r},installable:!1}};"
    )


MINIFIED = [
    ("resolveAgentBrowserBinary", "function resolveAgentBrowserBinary(options2={}){",
     f"{MARK}if({ANDROID})return null;"),
    ("installAgentBrowserBinary", "async function installAgentBrowserBinary(options2={}){",
     f"{MARK}if({ANDROID})throw new Error({BROWSER_REASON!r});"),
    ("prepareBrowserSessionState", "async function prepareBrowserSessionState(binaryPath,session,options2={}){",
     f"{MARK}if({ANDROID})return;"),
    ("browserEngineStatus", "function browserEngineStatus(options2={}){", status_guard(ANDROID)),
    ("codexReleaseUpdate", "async function codexReleaseUpdate(version5,cli,onCloud2=cloudHomeConfigured()){",
     f"{MARK}if({ANDROID})return;"),
]

READABLE = [
    ("resolveAgentBrowserBinary", "export function resolveAgentBrowserBinary(options = {}) {",
     f"  {MARK}if ({ANDROID_SPACED}) return null;"),
    ("installAgentBrowserBinary", "export async function installAgentBrowserBinary(options = {}) {",
     f"  {MARK}if ({ANDROID_SPACED}) throw new Error({BROWSER_REASON!r});"),
    ("prepareBrowserSessionState", "export async function prepareBrowserSessionState(binaryPath, session, options = {}) {",
     f"  {MARK}if ({ANDROID_SPACED}) return;"),
    ("browserEngineStatus", "export function browserEngineStatus(options = {}) {",
     f"  {MARK}if ({ANDROID_SPACED}) return {{ kind: \"unavailable\", reason: {BROWSER_REASON!r}, installable: false }};"),
]

LEGACY_VERSION_OVERRIDE = (
    'if(version5)return version5.startsWith("codex-cli 0.0.0")'
    '&&(cli.includes("codex")||String(process.env.OMB_ANDROID_APP)==="1")'
    '?{version:last3="codex-cli 0.167.0"}'
    ': {version:last3=version5};'
)


def applied(text: str, anchor: str, insert: str) -> bool:
    return re.search(re.escape(anchor) + r"\s*" + re.escape(insert), text) is not None


def patch_index(path: pathlib.Path) -> list[str]:
    text = path.read_text(encoding="utf-8")
    problems: list[str] = []
    # Migrate guards written with the previous browser reason to the current one.
    text = text.replace(BROWSER_REASON_PREV, BROWSER_REASON)
    for name, anchor, insert in MINIFIED:
        if applied(text, anchor, insert):
            continue
        if anchor not in text:
            problems.append(f"{path.name}: anchor for {name} not found")
            continue
        text = text.replace(anchor, anchor + insert, 1)
    text = text.replace(LEGACY_VERSION_OVERRIDE, "if(version5)return{version:last3=version5};", 1)
    # Intelligence UI teaching text: the compact revision replaces the earlier one
    # in place; only a tree that carries none gets it inserted.
    if IUI_TEACH_DECL not in text:
        if IUI_TEACH_DECL_OLD in text:
            text = text.replace(IUI_TEACH_DECL_OLD, IUI_TEACH_DECL, 1)
        elif "var IUI_TEACH=" not in text:
            text = text.replace(IUI_ANCHOR, IUI_TEACH_DECL + ";" + IUI_ANCHOR, 1)
        else:
            problems.append(f"{path.name}: an unknown Intelligence UI teaching text is present")
    if IUI_GUARD_OLD in text:
        text = text.replace(IUI_GUARD_OLD, IUI_GUARD, 1)
    if IUI_GUARD_PREV in text:
        text = text.replace(IUI_GUARD_PREV, IUI_GUARD, 1)
    # Browser teaching text (the short browser_* tools) next to the IUI text. The
    # current revision migrates the earlier copy in place, never duplicates it.
    if BROWSER_TEACH_DECL not in text:
        if BROWSER_TEACH_DECL_OLD in text:
            text = text.replace(BROWSER_TEACH_DECL_OLD, BROWSER_TEACH_DECL, 1)
        elif BROWSER_TEACH_DECL_OLD2 in text:
            text = text.replace(BROWSER_TEACH_DECL_OLD2, BROWSER_TEACH_DECL, 1)
        elif IUI_TEACH_DECL in text:
            text = text.replace(IUI_TEACH_DECL, BROWSER_TEACH_DECL + ";" + IUI_TEACH_DECL, 1)
        else:
            problems.append(f"{path.name}: cannot place the browser teaching text")
    # Frequency helper: add the mtime-keyed config cache and the ombIuiTeach body
    # that reads it, replacing the earlier uncached helper in place.
    if "function ombIuiCfg()" not in text:
        if IUI_CFG_HELPER_OLD in text:
            text = text.replace(IUI_CFG_HELPER_OLD, IUI_CFG_HELPER, 1)
        elif "function ombIuiFreq()" not in text:
            if IUI_FREQ_ANCHOR not in text:
                problems.append(f"{path.name}: replyHabitsPrompt frequency anchor not found")
            else:
                text = text.replace(IUI_FREQ_ANCHOR, IUI_CFG_HELPER + IUI_TEACH_FN + IUI_FREQ_ANCHOR, 1)
        else:
            problems.append(f"{path.name}: an uncached Intelligence UI frequency helper is present")
    elif "function ombIuiTeach()" not in text:
        if IUI_FREQ_ANCHOR not in text:
            problems.append(f"{path.name}: replyHabitsPrompt frequency anchor not found")
        else:
            text = text.replace(IUI_FREQ_ANCHOR, IUI_TEACH_FN + IUI_FREQ_ANCHOR, 1)
    if SCHEMA_ANCHOR in text and "ui:external_exports.object({iuiFrequency" not in text:
        text = text.replace(SCHEMA_ANCHOR, SCHEMA_INSERT, 1)
    if PATCH_SCHEMA_ANCHOR in text and "imageGen:imageGenPatchSchema.optional()}).extend({ui:" not in text:
        text = text.replace(PATCH_SCHEMA_ANCHOR, PATCH_SCHEMA_INSERT, 1)
    if not applied(text, IUI_ANCHOR, IUI_GUARD):
        if IUI_ANCHOR not in text:
            problems.append(f"{path.name}: replyHabitsPrompt anchor not found")
        else:
            text = text.replace(IUI_ANCHOR, IUI_ANCHOR + IUI_GUARD, 1)
    if not problems:
        path.write_text(text, encoding="utf-8")
    return problems


def migrate_readable(text: str) -> str:
    """Migrate an already-patched readable browser-engine.js in place.

    The previous revision of this script migrated the guard reason for
    index.js only, so a tree patched across both revisions kept the old
    reason guard and received the new one — the guard then appeared twice.
    Rewrite the old reason, then drop the adjacent duplicate marker line so
    every readable guard appears exactly once. Idempotent.
    """
    text = text.replace(BROWSER_REASON_PREV, BROWSER_REASON)
    lines = []
    for line in text.split("\n"):
        if lines and line == lines[-1] and MARK in line:
            continue
        lines.append(line)
    return "\n".join(lines)


def patch_readable(path: pathlib.Path) -> list[str]:
    text = migrate_readable(path.read_text(encoding="utf-8"))
    problems: list[str] = []
    for name, anchor, insert in READABLE:
        if applied(text, anchor, insert):
            continue
        if anchor not in text:
            problems.append(f"{path.name}: anchor for {name} not found")
            continue
        text = text.replace(anchor, anchor + "\n" + insert, 1)
    if not problems:
        path.write_text(text, encoding="utf-8")
    return problems


def verify(path: pathlib.Path) -> list[str]:
    text = path.read_text(encoding="utf-8")
    if path.name == "index.js":
        checks = MINIFIED + [("replyHabitsPrompt Intelligence UI guide", IUI_ANCHOR, IUI_GUARD)]
        if "function ombIuiTeach()" not in text:
            checks.append(("replyHabitsPrompt Intelligence UI frequency helper", IUI_FREQ_ANCHOR, IUI_GUARD))
        if "ui:external_exports.object({iuiFrequency" not in text:
            checks.append(("config schema ui.iuiFrequency", SCHEMA_ANCHOR, SCHEMA_INSERT))
        if "imageGen:imageGenPatchSchema.optional()}).extend({ui:" not in text:
            checks.append(("config PUT schema ui.iuiFrequency", PATCH_SCHEMA_ANCHOR, PATCH_SCHEMA_INSERT))
        if "var IUI_TEACH=" not in text:
            checks.append(("replyHabitsPrompt Intelligence UI text", IUI_ANCHOR, IUI_GUARD))
        if BROWSER_TEACH_DECL not in text:
            checks.append(("browser teaching text", IUI_ANCHOR, IUI_GUARD))
    else:
        checks = READABLE
    missing = [f"{path.name}: {name} guard missing" for name, anchor, insert in checks if not applied(text, anchor, insert)]
    if path.name != "index.js":
        if BROWSER_REASON_PREV in text:
            missing.append(f"{path.name}: stale browser reason still present")
        for name, anchor, insert in READABLE:
            if text.count(insert) > 1:
                missing.append(f"{path.name}: {name} guard duplicated")
    if path.name == "index.js" and "function ombIuiCfg()" not in text:
        missing.append(f"{path.name}: Intelligence UI frequency cache missing")
    if path.name == "index.js" and IUI_TEACH_DECL not in text:
        missing.append(f"{path.name}: Intelligence UI teaching text is not the compact revision")
    if path.name == "index.js" and LEGACY_VERSION_OVERRIDE in text:
        missing.append(f"{path.name}: stale Codex version override still present")
    if path.name == "index.js" and BROWSER_REASON_PREV in text:
        missing.append(f"{path.name}: stale browser reason still present")
    if path.name == "index.js" and BROWSER_TEACH_DECL_OLD in text:
        missing.append(f"{path.name}: stale browser teaching text still present")
    if path.name == "index.js" and BROWSER_TEACH_DECL_OLD2 in text:
        missing.append(f"{path.name}: stale browser teaching text still present")
    return missing


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("dist_server", help="staged/assets/app/dist-server")
    parser.add_argument("--check", action="store_true", help="verify only")
    args = parser.parse_args()

    root = pathlib.Path(args.dist_server)
    index = root / "index.js"
    engine = root / "server" / "browser-engine.js"
    if not index.is_file():
        print(f"error: missing {index}", file=sys.stderr)
        return 1

    problems: list[str] = []
    if args.check:
        problems += verify(index)
        if engine.is_file():
            problems += verify(engine)
    else:
        problems += patch_index(index)
        if engine.is_file():
            problems += patch_readable(engine)
    if problems:
        for problem in problems:
            print(f"error: {problem}", file=sys.stderr)
        return 1
    print(f"android server: {'verified' if args.check else 'patched'} index.js"
          + (", server/browser-engine.js" if engine.is_file() else ""))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
