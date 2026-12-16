import { basename } from "node:path";

/** Community Android discovers user npm installs as metadata in its terminal.
 * The agent backend never treats that inventory or old APK remnants as a
 * permission grant to install/run optional engines. */
export function androidTerminalOnlyCli(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.MOZE_RUNTIME_PROFILE === "community-byo" && env.OMB_ANDROID_APP === "1";
}

export const ANDROID_TERMINAL_ONLY_CLI_MESSAGE =
  "Optional CLI engines on Moze Community for Android are user-installed and terminal-only. Use the paired computer for native agent engines.";

export function optionalAndroidCliCommand(executable: string): boolean {
  const name = basename(executable.replaceAll("\\", "/")).toLowerCase();
  return /^(?:npm|npx|codex|dsh|opencode(?:2-node)?|claude(?:-code)?|gemini(?:-cli)?|hermes|kimi(?:-code)?|grok|agy|antigravity|cursor-agent|droid|goose)(?:[.-](?:android|arm64|aarch64))?(?:\.exe)?$/.test(name) ||
    /^lib(?:codex|dsh_cli|opencode_cli)\.so$/.test(name) ||
    /(?:^|[\\/])(?:\.moze-npm|engines-npm|engines-standalone)(?:[\\/]|$)/.test(executable);
}
