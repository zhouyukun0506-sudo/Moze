#!/usr/bin/env python3
"""Verify Flutter MethodChannel parity across Dart, Android (Kotlin), and macOS (Swift)."""

from __future__ import annotations

import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
DART_DIR = ROOT / "flutter_module" / "lib"
KT_DIR = ROOT / "app" / "src" / "main" / "java" / "com" / "openmausbot" / "android" / "feature" / "flutter"
SWIFT_BRIDGE = ROOT / "macos_host" / "macos" / "Runner" / "MozeFrontendBridge.swift"

ANDROID_ONLY_ALLOWLIST = {
    "previewPhoneWorkspaceShare", "publishPhoneWorkspaceShare", "cancelPhoneWorkspaceShare",
    "pollPhoneRelay", "confirmPhoneRelay", "finishPhoneRelay", "executePhoneRelay",
    "closePhoneRelay", "disconnectPhoneRelay", "rememberLocalPhoneReadingAnchor",
    "getPhoneCollaboration", "setPhoneCollaboration", "pausePhoneCollaboration", "resumePhoneCollaboration",
    "chooseRelayPhotos", "clearRelayPhotos",
    "getFlutterWindow",
    "openFlutterWindow",
    # Android Companion client & remote desktop viewer
    "connectComputer",
    "connectComputerQr",
    "disconnectComputer",
    "setAssistantMac",
    "getComputerConnections",
    "setComputerHandoffAccess",
    "checkComputerConnection",
    "getComputerDesktopFrame",
    "getComputerDesktopInfo",
    "getComputerDesktopWindows",
    "computerThreadFusion",
    "getComputerThreadMessages",
    "getComputerWorkspace",
    "getDiscoveredComputers",
    "openComputerDesktop",
    "openRemoteDesktop",
    "openRustDeskConnection",
    "getRemoteControlState",
    "focusComputerDesktopWindow",
    "requestComputerDesktopPermissions",
    "runComputerCheck",
    "scanPairingQr",
    "sendComputerDesktopInput",
    "pickDesktopFiles",
    "desktopUploadProgress",
    "cancelDesktopUpload",
    "uploadDesktopFile",
    "sendComputerThreadMessage",
    "startDesktopVideo",
    "stopDesktopVideo",
    "undoComputerCheck",
    "updateComputerEndpoint",
    # Android native browser split / camera / voice / provider setup activity
    "browserPaneAction",
    "setVirtualScreenActive",
    "requestChatCamera",
    "startVoiceInput",
    "openAiProviderSetup",
    "openNativeChat",
    "openNativeSurface",
    # Android camera PlatformView sub-channel (moze/chat-camera)
    "start",
    "capture",
    "flip",
    "retake",
    "use",
    # Android-only Settings -> Tools and data -> Terminal & CLI channel
    # (com.openmausbot.android/cli-tools): local command execution, local JS
    # CLI install/update/remove and the APK upgrade path have no macOS
    # counterpart. The Kotlin handlers are still scanned below.
    "ptyStart", "ptyRead", "ptyInput", "ptyStop", "ptyResume", "engineSetup",
    "getTerminalState",
    "getNpmInventory",
    "prepareCompanionFile",
    "receiveCompanionFile",
    "companionFileProgress",
    "cancelCompanionFile",
    "locateCompanionFile",
    "getBundledClis",
    "listCliTools",
    "terminalHistory",
    "clearTerminalHistory",
    "runCommand",
    "cancelCommand",
    "pickJsCli",
    "installJsCli",
    "removeJsCli",
    "pickApkForUpdate",
    "installPickedApk",
    "openInstallSettings",
}

MACOS_ONLY_ALLOWLIST = {
    # macOS Companion host server controls
    "getPairedPhoneSnapshot", "toggleCompact", "compactStatus",
    "requestPhoneRelay", "readPhoneRelay", "getPhoneRelayState", "disconnectMacPhoneRelay",
    "pickPhoneRelayFile", "savePhoneRelayFile", "pastePhoneRelayClipboard",
    "getPhoneAccessState", "renamePairedPhone", "revokePairedPhone", "desktopCommand",
    "setPhoneAccessEnabled", "setPairedPhoneCapability", "reverifyCompanionTls",
    # macOS frame-timing probe (guarded by bool.fromEnvironment('MOZE_FRAME_TIMING'))
    "recordFrameTimings",
}


def extract_dart_methods() -> dict[str, set[str]]:
    methods: dict[str, set[str]] = {}
    pattern = re.compile(r"""invoke(?:List|Map)?Method(?:<[^;()]*>)?\s*\(\s*['"]([A-Za-z0-9_]+)['"]""", re.S)
    for dart_file in sorted(DART_DIR.rglob("*.dart")):
        text = dart_file.read_text(encoding="utf-8", errors="ignore")
        for match in pattern.finditer(text):
            methods.setdefault(match.group(1), set()).add(dart_file.relative_to(DART_DIR).as_posix())
    return methods


def extract_kotlin_when_cases(path: pathlib.Path, var_name: str) -> set[str]:
    text = path.read_text(encoding="utf-8", errors="ignore")
    marker = f"when ({var_name})"
    start = text.find(marker)
    if start == -1:
        return set()
    brace_open = text.find("{", start)
    depth = 0
    end = len(text)
    for idx in range(brace_open, len(text)):
        ch = text[idx]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                end = idx
                break
    block = text[brace_open:end]
    found: set[str] = set()
    for line in block.splitlines():
        m = re.match(r'^\s*((?:"[A-Za-z0-9_]+"(?:\s*,\s*)?)+)\s*->', line)
        if m:
            found.update(re.findall(r'"([A-Za-z0-9_]+)"', m.group(1)))
    return found


def extract_android_methods() -> set[str]:
    found: set[str] = set()
    found |= extract_kotlin_when_cases(KT_DIR / "FlutterHomeActivity.kt", "call.method")
    found |= extract_kotlin_when_cases(KT_DIR / "MozeWorkspaceSettings.kt", "call.method")
    found |= extract_kotlin_when_cases(KT_DIR / "MozeBoardChannel.kt", "call.method")
    found |= extract_kotlin_when_cases(KT_DIR / "MozeChatCamera.kt", "call.method")
    found |= extract_kotlin_when_cases(KT_DIR / "MozeCliTerminalChannel.kt", "call.method")
    # MozeBoardChannel.request() also switches on call.method
    board_text = (KT_DIR / "MozeBoardChannel.kt").read_text(encoding="utf-8", errors="ignore")
    req_idx = board_text.find("private fun request(call: MethodCall)")
    if req_idx != -1:
        sub = board_text[req_idx:]
        for m in re.finditer(r'^\s*((?:"[A-Za-z0-9_]+"(?:\s*,\s*)?)+)\s*->', sub, re.M):
            found.update(re.findall(r'"([A-Za-z0-9_]+)"', m.group(1)))
    return found


def extract_swift_switch_cases(block: str) -> set[str]:
    found: set[str] = set()
    for line in block.splitlines():
        m = re.match(r'^\s*case\s+((?:"[A-Za-z0-9_]+"(?:\s*,\s*)?)+)\s*:', line)
        if m:
            found.update(re.findall(r'"([A-Za-z0-9_]+)"', m.group(1)))
    return found


def extract_macos_methods() -> set[str]:
    text = SWIFT_BRIDGE.read_text(encoding="utf-8", errors="ignore")
    found: set[str] = set()
    # Direct handlers in install(on:) / handle(_:args:)
    for arr_match in re.finditer(r'if\s+\[([^\]]+)\]\.contains\(call\.method\)', text):
        found.update(re.findall(r'"([A-Za-z0-9_]+)"', arr_match.group(1)))
    for arr_match in re.finditer(r'if\s+\[([^\]]+)\]\.contains\(method\)', text):
        found.update(re.findall(r'"([A-Za-z0-9_]+)"', arr_match.group(1)))
    found.update(re.findall(r'^\s*if\s+call\.method\s*==\s*"([A-Za-z0-9_]+)"', text, re.M))
    if 'method == "recordFrameTimings"' in text:
        found.add("recordFrameTimings")
    for name in ("getPrimaryCore", "setPrimaryCore", "getPairedPhoneSnapshot"):
        if f'method == "{name}"' in text:
            found.add(name)
    desktop_tools = SWIFT_BRIDGE.with_name("MozeDesktopTools.swift")
    if desktop_tools.is_file():
        desktop = desktop_tools.read_text(encoding="utf-8")
        if 'app.moze.macos/productivity' in desktop and '"desktopCommand"' in desktop:
            found.add("desktopCommand")
    window = SWIFT_BRIDGE.with_name("MainFlutterWindow.swift").read_text(encoding="utf-8")
    found.update(extract_swift_switch_cases(window) & {"toggleCompact", "compactStatus"})


    for fn_sig in [
        "private func workspaceSetting(_ method: String",
        "private func handle(_ method: String",
        "private func handleBoard(_ method: String",
    ]:
        pos = text.find(fn_sig)
        if pos == -1:
            continue
        sw = text.find("switch method {", pos)
        if sw == -1:
            continue
        brace_open = text.find("{", sw)
        depth = 0
        end = len(text)
        for idx in range(brace_open, len(text)):
            ch = text[idx]
            if ch == "{":
                depth += 1
            elif ch == "}":
                depth -= 1
                if depth == 0:
                    end = idx
                    break
        found |= extract_swift_switch_cases(text[brace_open:end])
    return found


CONTRACTS = {"getWidgetPayload": ("id",), "getWidgetState": ("key",),
             "saveWidgetState": ("key", "state"), "updateComputerEndpoint": ("id", "url")}


def contract_errors(dart, android_text, swift_text):
    errors = []
    for name, fields in CONTRACTS.items():
        paths = dart.get(name, set())
        if not paths:
            errors.append(f"Dart: missing shared call {name}")
            continue
        for path in paths:
            source = (DART_DIR / path).read_text()
            method = "invokeMethod<void>" if name == "saveWidgetState" else r"invokeMapMethod<[^()]+>"
            calls = re.findall(method + r"""\(\s*['"]""" + name + r"""['"]\s*,\s*\{([^}]+)\}""", source)
            if not calls or any(any(not re.search(r"""['"]""" + k + r"""['"]\s*:""", body)
                                    for k in fields) for body in calls):
                errors.append(f"Dart: {path} {name} expects map arguments {fields}")
        block = re.search(r'"' + name + r'"\s*->(.+?)(?=\n\s*"\w+"\s*->)', android_text, re.S)
        if not block or "result.success(" not in block[1] or any('("' + f + '")' not in block[1] for f in fields):
            errors.append(f"Android: {name} missing expected result/arguments {fields}")
        if name not in ANDROID_ONLY_ALLOWLIST:
            block = re.search(r'case "' + name + r'":(.+?)(?=\n\s*case )', swift_text, re.S)
            if not block or "return try" not in block[1] or any('args["' + f + '"]' not in block[1] for f in fields):
                errors.append(f"macOS: {name} missing expected result/arguments {fields}")
    return errors


def main() -> int:
    dart = extract_dart_methods()
    android = extract_android_methods()
    macos = extract_macos_methods()

    dart_names = set(dart.keys())
    missing_android = sorted((dart_names - android) - MACOS_ONLY_ALLOWLIST)
    missing_macos = sorted((dart_names - macos) - ANDROID_ONLY_ALLOWLIST)

    print(f"Dart MethodChannel invocations: {len(dart_names)}")
    print(f"Android handlers: {len(android)}")
    print(f"macOS handlers:   {len(macos)}")

    if missing_android:
        print("\nERROR: Missing on Android (not in MACOS_ONLY_ALLOWLIST):")
        for name in missing_android:
            print(f"  - {name} ({', '.join(sorted(dart[name]))})")

    if missing_macos:
        print("\nERROR: Missing on macOS (not in ANDROID_ONLY_ALLOWLIST):")
        for name in missing_macos:
            print(f"  - {name} ({', '.join(sorted(dart[name]))})")

    errors = contract_errors(dart, (KT_DIR / "FlutterHomeActivity.kt").read_text(), SWIFT_BRIDGE.read_text())
    for error in errors:
        print("ERROR:", error)
    if not missing_android and not missing_macos and not errors:
        print("\nPASS: All shared MethodChannel methods are covered on both Android and macOS.")
        return 0
    return 1


if __name__ == "__main__":
    sys.exit(main())
