/**
 * OpenMausBot Android fallback for `@deepseek-ai/node-addon-system/flock`.
 *
 * Upstream this module loads a Node-API addon (`system.node`) whose `tryLock`
 * performs a non-blocking `flock(2)` on the caller's descriptor. There is no
 * bionic/arm64 prebuild, and Node core exposes no `flock`, so this file
 * implements the same contract with a directory-based advisory lock beside the
 * locked file:
 *
 *   <locked path>.omb-flock/
 *       pid        the owner's pid
 *
 * The owner is reclaimed when its pid is no longer alive, so a crashed writer
 * never blocks a successor. Re-locking from the same process always succeeds:
 * the caller (the JSONL session lease) already serializes writers in-process,
 * which is the same reasoning the browser worker documents when it stubs the
 * native entry to immediate success.
 *
 * Any failure to establish the advisory lock (read-only directory, no /proc
 * descriptor, unexpected errno) degrades to success instead of wedging a
 * session boot: an unlocked single writer is still correct, a refused one is
 * not.
 *
 * API compatibility:
 *   tryLockExclusive(fd) -> Promise<void>, rejects with code EAGAIN/EWOULDBLOCK
 *                           when another live process owns the lock.
 */

import { mkdirSync, readFileSync, readlinkSync, rmSync, writeFileSync } from "node:fs";

const SUFFIX = ".omb-flock";
const owned = new Set();
let exitHookInstalled = false;

function installExitHook() {
  if (exitHookInstalled) return;
  exitHookInstalled = true;
  process.once("exit", () => {
    for (const dir of owned) {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch {}
    }
    owned.clear();
  });
}

function lockedPath(fd) {
  try {
    const target = readlinkSync(`/proc/self/fd/${fd}`);
    if (target && !target.includes(" (deleted)")) return target;
    return undefined;
  } catch {
    return undefined;
  }
}

function pidAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return error?.code === "EPERM";
  }
}

function readOwner(dir) {
  try {
    const raw = readFileSync(`${dir}/pid`, "utf8").trim();
    const pid = Number(raw);
    return Number.isInteger(pid) && pid > 0 ? pid : undefined;
  } catch {
    return undefined;
  }
}

/** Returns "acquired" | "own" | "busy". */
function acquire(dir) {
  for (let attempt = 0; attempt < 2; attempt += 1) {
    try {
      mkdirSync(dir);
      try {
        writeFileSync(`${dir}/pid`, `${process.pid}\n`);
      } catch {}
      return "acquired";
    } catch (error) {
      if (error?.code !== "EEXIST") return "acquired";
      const owner = readOwner(dir);
      if (owner === process.pid) return "own";
      if (owner !== undefined && pidAlive(owner)) return "busy";
      // Stale (or half-created) lock from a dead owner: reclaim it once.
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch {
        return "busy";
      }
    }
  }
  return "busy";
}

function contentionError() {
  const error = new Error("EAGAIN: flock failed");
  error.code = "EAGAIN";
  error.errno = 11;
  error.syscall = "flock";
  return error;
}

/**
 * Attempt an exclusive, nonblocking lock on the caller's open descriptor.
 * The descriptor itself is never locked, read, written or closed; ownership
 * remains with the caller.
 */
export async function tryLockExclusive(fd) {
  const target = lockedPath(fd);
  if (target === undefined) return; // No /proc: a single writer is assumed.
  const dir = `${target}${SUFFIX}`;
  if (owned.has(dir)) return;
  const state = acquire(dir);
  if (state === "busy") throw contentionError();
  owned.add(dir);
  installExitHook();
}

export default { tryLockExclusive };
