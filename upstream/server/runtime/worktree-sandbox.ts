// Per-CWD write leases and single-writer git worktree sandboxes for parallel agent runs.
import { execFile } from "node:child_process";
import { appendFileSync, mkdirSync, readFileSync, realpathSync } from "node:fs";
import { resolve, relative, isAbsolute } from "node:path";
import { promisify } from "node:util";
import { randomUUID } from "node:crypto";

const execFileAsync = promisify(execFile);

export const DEFAULT_CWD_LEASE_TTL_MS = 10 * 60 * 1000;
export const WORKTREES_DIR_NAME = ".moze-worktrees";
const ID_PATTERN = /^[A-Za-z0-9_-]{1,48}$/;
const MAX_BUFFER = 16 * 1024 * 1024;

export interface ActiveCwdLease {
  cwd: string;
  leaseId: string;
  holderId: string;
  acquiredAt: number;
  expiresAt: number;
}

export type AcquireLeaseResult =
  | { ok: true; leaseId: string; expiresAt: number }
  | { ok: false; holderId: string; expiresAt: number };

export type RenewLeaseResult = { ok: true; expiresAt: number } | { ok: false };

export interface CwdWriteLockRegistryOptions {
  now?: () => number;
  defaultTtlMs?: number;
}

/** In-process exclusive write leases keyed by canonical cwd. Expired leases are swept lazily on every operation. */
export class CwdWriteLockRegistry {
  private readonly leases = new Map<string, ActiveCwdLease>();
  private readonly now: () => number;
  private readonly defaultTtlMs: number;

  constructor(opts: CwdWriteLockRegistryOptions = {}) {
    this.now = opts.now ?? Date.now;
    this.defaultTtlMs = opts.defaultTtlMs ?? DEFAULT_CWD_LEASE_TTL_MS;
  }

  private canonicalCwd(cwd: string): string {
    const abs = resolve(cwd);
    try {
      return realpathSync(abs);
    } catch {
      return abs;
    }
  }

  private ttl(ttlMs?: number): number {
    const value = ttlMs ?? this.defaultTtlMs;
    if (!Number.isFinite(value) || value <= 0) throw new Error(`Invalid lease TTL: ${value}`);
    return value;
  }

  private sweep(): void {
    const now = this.now();
    for (const [key, lease] of this.leases) {
      if (lease.expiresAt <= now) this.leases.delete(key);
    }
  }

  acquire(cwd: string, holderId: string, ttlMs?: number): AcquireLeaseResult {
    const key = this.canonicalCwd(cwd);
    const ttlMsResolved = this.ttl(ttlMs);
    this.sweep();
    const existing = this.leases.get(key);
    if (existing) return { ok: false, holderId: existing.holderId, expiresAt: existing.expiresAt };
    const now = this.now();
    const lease: ActiveCwdLease = {
      cwd: key,
      leaseId: randomUUID(),
      holderId,
      acquiredAt: now,
      expiresAt: now + ttlMsResolved,
    };
    this.leases.set(key, lease);
    return { ok: true, leaseId: lease.leaseId, expiresAt: lease.expiresAt };
  }

  renew(cwd: string, leaseId: string, ttlMs?: number): RenewLeaseResult {
    const key = this.canonicalCwd(cwd);
    const ttlMsResolved = this.ttl(ttlMs);
    this.sweep();
    const existing = this.leases.get(key);
    if (!existing || existing.leaseId !== leaseId) return { ok: false };
    existing.expiresAt = this.now() + ttlMsResolved;
    return { ok: true, expiresAt: existing.expiresAt };
  }

  release(cwd: string, leaseId: string): boolean {
    const key = this.canonicalCwd(cwd);
    this.sweep();
    const existing = this.leases.get(key);
    if (!existing || existing.leaseId !== leaseId) return false;
    this.leases.delete(key);
    return true;
  }

  activeLeases(): ActiveCwdLease[] {
    this.sweep();
    return [...this.leases.values()].map((l) => ({ ...l })).sort((a, b) => a.expiresAt - b.expiresAt);
  }
}

export interface AllocateWorktreeOptions {
  repoRoot: string;
  branchBase?: string;
  agentId: string;
  runId: string;
}

export interface AllocatedWorktree {
  worktreePath: string;
  branch: string;
  baseCommit: string;
}

export interface ConflictPreview {
  hasConflicts: boolean;
  conflictFiles: string[];
  method: "merge-tree" | "overlap";
}

export interface WorktreeDiffInspection {
  baseCommit: string;
  headCommit: string;
  branch: string;
  statusPorcelain: string;
  changedFiles: string[];
  uncommittedFiles: string[];
  committedStat: string;
  uncommittedStat: string;
  conflictPreview: ConflictPreview;
}

export type MergeStrategy = "no-ff" | "squash";

export interface MergeWorktreeOptions {
  repoRoot: string;
  worktreePath: string;
  branch: string;
  commitMessage?: string;
  strategy?: MergeStrategy;
}

export type MergeWorktreeResult =
  | { ok: true; mergeCommit: string }
  | { ok: false; conflictFiles: string[]; reason?: string };

export interface DiscardWorktreeOptions {
  repoRoot: string;
  worktreePath: string;
  branch: string;
}

interface GitResult {
  code: number;
  stdout: string;
  stderr: string;
}

async function runGit(cwd: string, args: string[], okCodes: readonly number[] = [0]): Promise<GitResult> {
  try {
    const { stdout, stderr } = await execFileAsync("git", args, {
      cwd,
      encoding: "utf8",
      maxBuffer: MAX_BUFFER,
      timeout: 60_000,
      windowsHide: true,
      env: { ...process.env, GIT_TERMINAL_PROMPT: "0" },
    });
    return { code: 0, stdout, stderr };
  } catch (err) {
    const e = err as { code?: number | string; stdout?: string; stderr?: string; message?: string };
    const code = typeof e.code === "number" ? e.code : 1;
    if (okCodes.includes(code)) return { code, stdout: e.stdout ?? "", stderr: e.stderr ?? "" };
    throw new Error(`git ${args.join(" ")} failed (exit ${code}): ${(e.stderr || e.stdout || e.message || "").trim()}`);
  }
}

function assertId(label: string, value: string): void {
  if (!ID_PATTERN.test(value)) throw new Error(`Invalid ${label}: must match [A-Za-z0-9_-]{1,48}`);
}

function parsePorcelainPaths(porcelain: string): string[] {
  const paths: string[] = [];
  for (const line of porcelain.split("\n")) {
    if (!line.trim()) continue;
    let p = line.slice(3).trim();
    const arrow = p.indexOf(" -> ");
    if (arrow !== -1) p = p.slice(arrow + 4).trim();
    if (p.startsWith('"') && p.endsWith('"')) p = p.slice(1, -1);
    paths.push(p);
  }
  return paths;
}

function isWorktreesMetadataPath(p: string): boolean {
  return p === WORKTREES_DIR_NAME || p.startsWith(`${WORKTREES_DIR_NAME}/`);
}

export class GitWorktreeSandbox {
  private readonly defaultStrategy: MergeStrategy;

  constructor(opts: { mergeStrategy?: MergeStrategy } = {}) {
    this.defaultStrategy = opts.mergeStrategy ?? "no-ff";
  }

  async isGitRepository(repoRoot: string): Promise<boolean> {
    try {
      await runGit(repoRoot, ["rev-parse", "--show-toplevel"]);
      return true;
    } catch {
      return false;
    }
  }

  async resolveRepoRoot(repoRoot: string): Promise<string> {
    const res = await runGit(repoRoot, ["rev-parse", "--show-toplevel"]);
    return realpathSync(res.stdout.trim());
  }

  async allocateWorktree(opts: AllocateWorktreeOptions): Promise<AllocatedWorktree> {
    const { agentId, runId } = opts;
    assertId("agentId", agentId);
    assertId("runId", runId);

    const repoRoot = await this.resolveRepoRoot(opts.repoRoot);
    const branch = `moze-wt/${runId}/${agentId}`;
    const worktreePath = resolve(repoRoot, WORKTREES_DIR_NAME, `${runId}-${agentId}`);
    const startPoint = opts.branchBase?.trim() || "HEAD";

    const base = await runGit(repoRoot, ["rev-parse", "--verify", `${startPoint}^{commit}`]);
    const baseCommit = base.stdout.trim();

    await this.ensureWorktreesExcluded(repoRoot);
    await runGit(repoRoot, ["worktree", "add", "-b", branch, worktreePath, baseCommit]);
    return { worktreePath, branch, baseCommit };
  }

  private async ensureWorktreesExcluded(repoRoot: string): Promise<void> {
    const commonDirRaw = (await runGit(repoRoot, ["rev-parse", "--git-common-dir"])).stdout.trim();
    const commonDir = resolve(repoRoot, commonDirRaw);
    const excludePath = resolve(commonDir, "info", "exclude");
    const pattern = `/${WORKTREES_DIR_NAME}/`;
    let content = "";
    try {
      content = readFileSync(excludePath, "utf8");
    } catch {
      mkdirSync(resolve(commonDir, "info"), { recursive: true });
    }
    const lines = content.split(/\r?\n/).map((l) => l.trim());
    if (!lines.includes(pattern)) {
      const prefix = content.length > 0 && !content.endsWith("\n") ? "\n" : "";
      appendFileSync(excludePath, `${prefix}${pattern}\n`, "utf8");
    }
  }

  async inspectDiff(repoRoot: string, worktreePath: string, baseCommit: string): Promise<WorktreeDiffInspection> {
    const canonicalRepo = await this.resolveRepoRoot(repoRoot);
    const [status, statCommitted, statUncommitted, head, branchRes, mainHead] = await Promise.all([
      runGit(worktreePath, ["status", "--porcelain"]),
      runGit(worktreePath, ["diff", "--stat", `${baseCommit}..HEAD`]),
      runGit(worktreePath, ["diff", "--stat", "HEAD"]),
      runGit(worktreePath, ["rev-parse", "HEAD"]),
      runGit(worktreePath, ["rev-parse", "--abbrev-ref", "HEAD"]),
      runGit(canonicalRepo, ["rev-parse", "HEAD"]),
    ]);

    const headCommit = head.stdout.trim();
    const currentMain = mainHead.stdout.trim();
    const uncommittedFiles = parsePorcelainPaths(status.stdout);
    const committedFiles = (await runGit(worktreePath, ["diff", "--name-only", `${baseCommit}..HEAD`])).stdout
      .split("\n").map((s) => s.trim()).filter(Boolean);
    const changedFiles = [...new Set([...committedFiles, ...uncommittedFiles])].sort();

    const conflictPreview = await this.previewConflicts(canonicalRepo, currentMain, headCommit, baseCommit, changedFiles, uncommittedFiles);
    return {
      baseCommit,
      headCommit,
      branch: branchRes.stdout.trim(),
      statusPorcelain: status.stdout,
      changedFiles,
      uncommittedFiles,
      committedStat: statCommitted.stdout.trim(),
      uncommittedStat: statUncommitted.stdout.trim(),
      conflictPreview,
    };
  }

  private async previewConflicts(
    repoRoot: string,
    mainHead: string,
    wtHead: string,
    baseCommit: string,
    wtChangedFiles: string[],
    uncommittedFiles: string[],
  ): Promise<ConflictPreview> {
    const mainDiff = await runGit(repoRoot, ["diff", "--name-only", `${baseCommit}..${mainHead}`]);
    const mainFiles = new Set(mainDiff.stdout.split("\n").map((s) => s.trim()).filter(Boolean));
    const dirtyOverlap = uncommittedFiles.filter((f) => mainFiles.has(f));

    const mt = mainHead === wtHead
      ? null
      : await runGit(repoRoot, ["merge-tree", "--write-tree", "--name-only", "-z", mainHead, wtHead], [0, 1]).catch(() => null);
    if (mainHead === wtHead || (mt && (mt.code === 0 || mt.code === 1))) {
      const conflictFiles = [...dirtyOverlap];
      if (mt && mt.code === 1) {
        const parts = mt.stdout.split("\0");
        for (let i = 1; i < parts.length; i++) {
          const entry = parts[i];
          if (!entry) break;
          if (!entry.startsWith("CONFLICT") && !entry.startsWith("Auto-merging")) conflictFiles.push(entry);
        }
      }
      const unique = [...new Set(conflictFiles)].sort();
      return { hasConflicts: unique.length > 0, conflictFiles: unique, method: "merge-tree" };
    }

    const overlap = wtChangedFiles.filter((f) => mainFiles.has(f));
    return { hasConflicts: overlap.length > 0, conflictFiles: overlap, method: "overlap" };
  }

  private async targetDirtyFiles(repoRoot: string): Promise<string[]> {
    const status = await runGit(repoRoot, ["status", "--porcelain"]);
    return parsePorcelainPaths(status.stdout).filter((p) => !isWorktreesMetadataPath(p));
  }

  private async abortMerge(repoRoot: string, strategy: MergeStrategy): Promise<void> {
    if (strategy === "squash") {
      await runGit(repoRoot, ["reset", "--hard", "HEAD"]);
      await runGit(repoRoot, ["clean", "-fd", "--", `.`]);
    } else {
      const aborted = await runGit(repoRoot, ["merge", "--abort"]).catch(() => null);
      if (!aborted) {
        await runGit(repoRoot, ["reset", "--hard", "HEAD"]);
      }
    }
  }

  async mergeWorktree(opts: MergeWorktreeOptions): Promise<MergeWorktreeResult> {
    const repoRoot = await this.resolveRepoRoot(opts.repoRoot);
    const strategy = opts.strategy ?? this.defaultStrategy;
    const message = opts.commitMessage?.trim() || `moze: merge ${opts.branch}`;

    const wtStatus = await runGit(opts.worktreePath, ["status", "--porcelain"]);
    if (wtStatus.stdout.trim()) {
      await runGit(opts.worktreePath, ["add", "-A"]);
      await runGit(opts.worktreePath, [
        "-c", "user.name=Moze Worktree",
        "-c", "user.email=moze-worktree@localhost",
        "commit", "-m", message,
      ]);
    }

    const dirty = await this.targetDirtyFiles(repoRoot);
    if (dirty.length > 0) {
      return { ok: false, conflictFiles: [], reason: `Target working tree is dirty: ${dirty.join(", ")}` };
    }

    const mergeArgs = strategy === "squash"
      ? ["merge", "--squash", "--no-edit", opts.branch]
      : ["merge", "--no-ff", "--no-edit", opts.branch];

    const mergeResult = await runGit(repoRoot, mergeArgs, [0, 1]);

    if (mergeResult.code !== 0) {
      const unmerged = await runGit(repoRoot, ["diff", "--name-only", "--diff-filter=U"]);
      const conflictFiles = unmerged.stdout.split("\n").map((s) => s.trim()).filter(Boolean);
      await this.abortMerge(repoRoot, strategy);
      const remainingDirty = await this.targetDirtyFiles(repoRoot);
      if (remainingDirty.length > 0) {
        return { ok: false, conflictFiles, reason: `Merge aborted with leftover changes: ${remainingDirty.join(", ")}` };
      }
      return { ok: false, conflictFiles };
    }

    let mergeCommit: string;
    if (strategy === "squash") {
      await runGit(repoRoot, [
        "-c", "user.name=Moze Worktree",
        "-c", "user.email=moze-worktree@localhost",
        "commit", "--allow-empty", "-m", message,
      ]);
      mergeCommit = (await runGit(repoRoot, ["rev-parse", "HEAD"])).stdout.trim();
    } else {
      mergeCommit = (await runGit(repoRoot, ["rev-parse", "HEAD"])).stdout.trim();
    }

    await this.discardWorktree({ repoRoot, worktreePath: opts.worktreePath, branch: opts.branch });
    return { ok: true, mergeCommit };
  }

  async discardWorktree(opts: DiscardWorktreeOptions): Promise<{ ok: true }> {
    const repoRoot = await this.resolveRepoRoot(opts.repoRoot);
    const worktreesRoot = resolve(repoRoot, WORKTREES_DIR_NAME);
    const wtPath = resolve(opts.worktreePath);
    const rel = relative(worktreesRoot, wtPath);
    if (!rel || rel.startsWith("..") || isAbsolute(rel)) {
      throw new Error(`Refusing to remove worktree outside ${worktreesRoot}: ${wtPath}`);
    }

    const removed = await runGit(repoRoot, ["worktree", "remove", "--force", wtPath]).catch(() => null);
    if (!removed) {
      await runGit(repoRoot, ["worktree", "prune"]);
    }
    if (opts.branch) {
      await runGit(repoRoot, ["branch", "-D", opts.branch]).catch(() => null);
    }
    return { ok: true };
  }
}
