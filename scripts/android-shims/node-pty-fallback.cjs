"use strict";
/**
 * node-pty-fallback.cjs — pipe-based stand-in for `@lydell/node-pty` on Android.
 *
 * OpenCode imports `node-pty` eagerly (the shell/terminal service), and there is
 * no bionic/arm64 prebuild: the shipped `pty.node` is glibc/macOS only. Rather
 * than removing the capability, this module implements the same small surface
 * over `child_process.spawn` with pipes:
 *
 *   spawn(file, args, opts) -> {
 *     pid, write(data), resize(cols, rows), kill(signal),
 *     onData(listener) -> { dispose() },
 *     onExit(listener) -> { dispose() },
 *   }
 *
 * What works: command output streaming, stdin writes, exit status, kill.
 * What does not: a real terminal. `isatty`, job control, alternate-screen TUIs
 * and terminal-size signals are unavailable because there is no PTY. OpenCode's
 * `bash` tool and ACP-driven command execution use this path and behave fine;
 * interactive TUIs would need a real PTY.
 *
 * The staging step installs this file at the exact path OpenCode's prelude
 * advertises (`OPENCODE_NODE_PTY_PATH`, i.e.
 * `assets/@lydell/node-pty-<platform>-<arch>/lib/index.js`).
 */

const { spawn } = require("node:child_process");

class PipeProc {
  constructor(file, args, options = {}) {
    this.cols = Number(options.cols) || 80;
    this.rows = Number(options.rows) || 24;
    this.writeQueue = [];
    this.dataListeners = new Set();
    this.exitListeners = new Set();
    this.exited = false;

    const spawnOptions = {
      cwd: options.cwd,
      env: options.env ?? process.env,
      stdio: ["pipe", "pipe", "pipe"],
      windowsHide: true,
    };

    try {
      this.child = spawn(file, args, spawnOptions);
    } catch (error) {
      this.child = undefined;
      this.pid = -1;
      queueMicrotask(() => this.#fail(error));
      return;
    }

    this.pid = this.child.pid ?? -1;

    const emit = (chunk) => {
      const text = Buffer.isBuffer(chunk) ? chunk.toString("utf8") : String(chunk);
      for (const listener of this.dataListeners) {
        try {
          listener(text);
        } catch {}
      }
    };

    this.child.stdout?.on("data", emit);
    this.child.stderr?.on("data", emit);

    this.child.on("error", (error) => this.#fail(error));
    this.child.on("exit", (code, signal) => this.#finish(code, signal));

    for (const chunk of this.writeQueue) this.child.stdin?.write(chunk);
    this.writeQueue.length = 0;
  }

  #fail(error) {
    const message = `node-pty (pipe fallback): ${error && error.message ? error.message : String(error)}\r\n`;
    for (const listener of this.dataListeners) {
      try {
        listener(message);
      } catch {}
    }
    this.#finish(127, undefined);
  }

  #finish(exitCode, signal) {
    if (this.exited) return;
    this.exited = true;
    const payload = { exitCode: typeof exitCode === "number" ? exitCode : 0, signal: signal ?? 0 };
    for (const listener of this.exitListeners) {
      try {
        listener(payload);
      } catch {}
    }
    this.dataListeners.clear();
    this.exitListeners.clear();
  }

  onData(listener) {
    this.dataListeners.add(listener);
    return { dispose: () => this.dataListeners.delete(listener) };
  }

  onExit(listener) {
    this.exitListeners.add(listener);
    return { dispose: () => this.exitListeners.delete(listener) };
  }

  write(data) {
    if (this.child?.stdin?.writable) this.child.stdin.write(data);
    else if (!this.exited) this.writeQueue.push(data);
  }

  resize(cols, rows) {
    // No PTY: remember the size so callers that read it back stay consistent.
    this.cols = Number(cols) || this.cols;
    this.rows = Number(rows) || this.rows;
  }

  kill(signal) {
    try {
      this.child?.kill(signal ?? "SIGHUP");
    } catch {}
  }

  pause() {
    this.child?.stdout?.pause();
    this.child?.stderr?.pause();
  }

  resume() {
    this.child?.stdout?.resume();
    this.child?.stderr?.resume();
  }

  destroy() {
    this.kill("SIGKILL");
  }

  get process() {
    return this.child;
  }
}

exports.spawn = (file, args, options) => new PipeProc(file, Array.isArray(args) ? args : [], options);
exports.PipeProc = PipeProc;
exports.default = { spawn: exports.spawn };
