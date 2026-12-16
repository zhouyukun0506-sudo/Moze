#!/usr/bin/env node
/**
 * acp-probe.mjs — minimal Agent Client Protocol smoke test.
 *
 *   node acp-probe.mjs --timeout-ms 90000 -- <command> [args...]
 *
 * Sends `initialize` (and, with `--session`, `session/new`) over stdin and
 * prints one JSON line per answer to stdout. Exit status:
 *   0  initialize returned a result (and session/new returned a result, if asked)
 *   2  a request failed or timed out
 *   3  the harness exited before answering
 *
 * The harness's stderr is mirrored to our stderr so failures stay visible.
 */

import { spawn } from "node:child_process";

const argv = process.argv.slice(2);
const separator = argv.indexOf("--");
if (separator < 0) {
  console.error("usage: acp-probe.mjs [--session] [--cwd DIR] [--timeout-ms N] -- <command> [args...]");
  process.exit(2);
}
const options = argv.slice(0, separator);
const command = argv.slice(separator + 1);
const timeoutMs = Number(options[options.indexOf("--timeout-ms") + 1]) || 90_000;
const wantSession = options.includes("--session");
const cwd = options.includes("--cwd") ? options[options.indexOf("--cwd") + 1] : process.cwd();
if (command.length === 0) {
  console.error("acp-probe: no command");
  process.exit(2);
}

const child = spawn(command[0], command.slice(1), { stdio: ["pipe", "pipe", "pipe"] });

let stdoutBuffer = "";
const pending = new Map();
let finished = false;

function finish(code, result) {
  if (finished) return;
  finished = true;
  try {
    child.kill("SIGKILL");
  } catch {}
  if (result !== undefined) process.stdout.write(`${JSON.stringify(result)}\n`);
  process.exit(code);
}

child.stdout.on("data", (chunk) => {
  stdoutBuffer += chunk.toString();
  for (;;) {
    const newline = stdoutBuffer.indexOf("\n");
    if (newline < 0) return;
    const line = stdoutBuffer.slice(0, newline).trim();
    stdoutBuffer = stdoutBuffer.slice(newline + 1);
    if (!line) continue;
    let message;
    try {
      message = JSON.parse(line);
    } catch {
      console.error(`acp-probe: non-JSON stdout line: ${line.slice(0, 400)}`);
      continue;
    }
    if (message.id !== undefined && pending.has(message.id)) {
      pending.get(message.id)(message);
      pending.delete(message.id);
    }
  }
});

child.stderr.on("data", (chunk) => process.stderr.write(chunk));

child.on("exit", (code, signal) => {
  if (finished) return;
  console.error(`acp-probe: harness exited early (code=${code} signal=${signal})`);
  finish(3);
});

function request(id, method, params) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error(`${method} timed out after ${timeoutMs} ms`));
    }, timeoutMs);
    pending.set(id, (message) => {
      clearTimeout(timer);
      if (message.error) reject(new Error(`${method} failed: ${JSON.stringify(message.error).slice(0, 800)}`));
      else resolve(message.result);
    });
    child.stdin.write(`${JSON.stringify({ jsonrpc: "2.0", id, method, params })}\n`);
  });
}

try {
  const initialize = await request(1, "initialize", {
    protocolVersion: 1,
    clientCapabilities: { fs: { readTextFile: true, writeTextFile: true }, terminal: true },
    clientInfo: { name: "openmausbot-android-verify", version: "1.0.0" },
  });
  process.stdout.write(`${JSON.stringify({ initialize })}\n`);
  if (wantSession) {
    const session = await request(2, "session/new", { cwd, mcpServers: [] });
    process.stdout.write(`${JSON.stringify({ session })}\n`);
  }
  finish(0);
} catch (error) {
  console.error(`acp-probe: ${error.message}`);
  finish(2);
}
