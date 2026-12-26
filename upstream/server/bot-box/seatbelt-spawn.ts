// Safe macOS Seatbelt wrapper for local stdio MCP servers and helper subprocesses.
// Fails closed on macOS if /usr/bin/sandbox-exec is missing or the SBPL profile is invalid.
import { existsSync } from "node:fs";
import { dirname, isAbsolute } from "node:path";
import {
  buildMacosSeatbeltProfile,
  buildSandboxExecArgs,
  type MacosSeatbeltOptions,
} from "./macos-seatbelt.ts";

export const SANDBOX_EXEC_BIN = "/usr/bin/sandbox-exec";

export interface SeatbeltSpawnOptions extends MacosSeatbeltOptions {
  /** If true, refuse to run unsandboxed on non-darwin platforms or if sandbox-exec is unavailable. */
  require?: boolean;
}

export interface SeatbeltSpawnCommand {
  command: string;
  args: string[];
  sandboxed: boolean;
  profile?: string;
}

function defaultMacosRuntimeReadRoots(command: string): string[] {
  const candidates = [
    "/opt/homebrew",
    "/usr/local",
    "/usr/bin",
    "/bin",
    dirname(process.execPath),
  ];
  if (isAbsolute(command)) {
    candidates.push(dirname(command));
  }
  const seen = new Set<string>();
  const out: string[] = [];
  for (const dir of candidates) {
    if (!dir || dir === "/" || seen.has(dir)) continue;
    if (existsSync(dir)) {
      seen.add(dir);
      out.push(dir);
    }
  }
  return out;
}

export function resolveSeatbeltSpawn(
  command: string,
  args: readonly string[],
  options: SeatbeltSpawnOptions,
): SeatbeltSpawnCommand {
  if (process.platform !== "darwin") {
    if (options.require) {
      throw new Error("macOS Seatbelt sandbox is required but current platform is not darwin");
    }
    return { command, args: [...args], sandboxed: false };
  }
  if (!existsSync(SANDBOX_EXEC_BIN)) {
    throw new Error(`macOS Seatbelt binary missing at ${SANDBOX_EXEC_BIN}; refusing unsandboxed launch`);
  }
  const mergedReadOnly = Array.from(
    new Set([
      ...(options.readOnlyRoots ?? []),
      ...defaultMacosRuntimeReadRoots(command),
    ]),
  );
  const profile = buildMacosSeatbeltProfile({
    workspaceRoot: options.workspaceRoot,
    readOnlyRoots: mergedReadOnly,
    ...(options.tempRoot !== undefined ? { tempRoot: options.tempRoot } : {}),
    ...(options.allowLoopbackOnly !== undefined ? { allowLoopbackOnly: options.allowLoopbackOnly } : {}),
    ...(options.deniedSecretPaths !== undefined ? { deniedSecretPaths: options.deniedSecretPaths } : {}),
  });
  return {
    command: SANDBOX_EXEC_BIN,
    args: buildSandboxExecArgs(profile, command, args),
    sandboxed: true,
    profile,
  };
}
