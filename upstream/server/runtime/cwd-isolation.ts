// Production CWD write-lease and Git worktree isolation coordinator.
// Shared project folders (outside DATA_DIR) take an exclusive write lease per turn;
// when a second concurrent writer targets the same Git repository, it automatically
// receives an isolated git worktree under .moze-worktrees/ instead of corrupting HEAD.
import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import {
  CwdWriteLockRegistry,
  GitWorktreeSandbox,
  type ActiveCwdLease,
  type AllocatedWorktree,
  type MergeStrategy,
  type MergeWorktreeResult,
  type WorktreeDiffInspection,
} from "./worktree-sandbox.ts";

export interface TurnCwdAcquisition {
  effectiveCwd: string;
  originalCwd: string;
  isolated: boolean;
  leaseId?: string;
  repoRoot?: string;
  worktree?: AllocatedWorktree;
  contestedBy?: string;
  release: () => void;
}

export class CwdWriteConflictError extends Error {
  readonly code = "cwd_write_locked";
  readonly status = 409;
  readonly holderId: string;

  constructor(cwd: string, holderId: string) {
    super(`Working directory ${cwd} is currently locked for writing by ${holderId}.`);
    this.name = "CwdWriteConflictError";
    this.holderId = holderId;
  }
}

export interface RecordedWorktree {
  runId: string;
  botId: string;
  threadId: string;
  repoRoot: string;
  worktreePath: string;
  branch: string;
  baseCommit: string;
  createdAt: number;
}

export function sanitizeWorktreeId(raw: string, fallback = "run"): string {
  const cleaned = raw.replace(/[^A-Za-z0-9_-]/g, "_").replace(/^_+|_+$/g, "");
  if (cleaned && cleaned.length <= 48) return cleaned;
  const hash = createHash("sha256").update(raw).digest("hex").slice(0, 8);
  const prefix = (cleaned || fallback).slice(0, 39);
  return `${prefix}-${hash}`;
}

export class TurnCwdCoordinator {
  readonly locks: CwdWriteLockRegistry;
  readonly sandbox: GitWorktreeSandbox;
  private readonly activeByKey = new Map<string, TurnCwdAcquisition>();
  private readonly worktreesByRun = new Map<string, RecordedWorktree>();

  constructor(options: { defaultTtlMs?: number; mergeStrategy?: MergeStrategy; now?: () => number } = {}) {
    this.locks = new CwdWriteLockRegistry({
      ...(options.defaultTtlMs !== undefined ? { defaultTtlMs: options.defaultTtlMs } : {}),
      ...(options.now !== undefined ? { now: options.now } : {}),
    });
    this.sandbox = new GitWorktreeSandbox({
      ...(options.mergeStrategy !== undefined ? { mergeStrategy: options.mergeStrategy } : {}),
    });
  }

  async acquire(input: {
    cwd: string;
    botId: string;
    threadId: string;
    runId: string;
    ownerKey?: string;
    ttlMs?: number;
  }): Promise<TurnCwdAcquisition> {
    const originalCwd = input.cwd;
    if (!originalCwd || !existsSync(originalCwd)) {
      return { effectiveCwd: originalCwd, originalCwd, isolated: false, release: () => {} };
    }
    const holderId = `${input.botId}:${input.threadId}:${input.runId}`;
    const ownerKey = input.ownerKey ?? holderId;
    const direct = this.locks.acquire(originalCwd, holderId, input.ttlMs);
    if (direct.ok) {
      let released = false;
      const acq: TurnCwdAcquisition = {
        effectiveCwd: originalCwd,
        originalCwd,
        isolated: false,
        leaseId: direct.leaseId,
        release: () => {
          if (released) return;
          released = true;
          this.locks.release(originalCwd, direct.leaseId);
          if (this.activeByKey.get(ownerKey) === acq) this.activeByKey.delete(ownerKey);
        },
      };
      this.activeByKey.set(ownerKey, acq);
      return acq;
    }

    const isGit = await this.sandbox.isGitRepository(originalCwd);
    if (!isGit) {
      throw new CwdWriteConflictError(originalCwd, direct.holderId);
    }
    const repoRoot = await this.sandbox.resolveRepoRoot(originalCwd);
    const worktree = await this.sandbox.allocateWorktree({
      repoRoot,
      agentId: sanitizeWorktreeId(input.botId, "bot"),
      runId: sanitizeWorktreeId(input.runId, "run"),
    });
    const wtLease = this.locks.acquire(worktree.worktreePath, holderId, input.ttlMs);
    const wtLeaseId = wtLease.ok ? wtLease.leaseId : undefined;
    let released = false;
    const acq: TurnCwdAcquisition = {
      effectiveCwd: worktree.worktreePath,
      originalCwd,
      isolated: true,
      ...(wtLeaseId ? { leaseId: wtLeaseId } : {}),
      repoRoot,
      worktree,
      contestedBy: direct.holderId,
      release: () => {
        if (released) return;
        released = true;
        if (wtLeaseId) this.locks.release(worktree.worktreePath, wtLeaseId);
        if (this.activeByKey.get(ownerKey) === acq) this.activeByKey.delete(ownerKey);
      },
    };
    this.activeByKey.set(ownerKey, acq);
    this.worktreesByRun.set(input.runId, {
      runId: input.runId,
      botId: input.botId,
      threadId: input.threadId,
      repoRoot,
      worktreePath: worktree.worktreePath,
      branch: worktree.branch,
      baseCommit: worktree.baseCommit,
      createdAt: Date.now(),
    });
    return acq;
  }

  releaseOwner(ownerKey: string): void {
    const acq = this.activeByKey.get(ownerKey);
    if (acq) acq.release();
  }

  activeLeases(): ActiveCwdLease[] {
    return this.locks.activeLeases();
  }

  recordedWorktree(runId: string): RecordedWorktree | undefined {
    return this.worktreesByRun.get(runId);
  }

  latestWorktreeForThread(threadId: string): RecordedWorktree | undefined {
    let found: RecordedWorktree | undefined;
    for (const wt of this.worktreesByRun.values()) {
      if (wt.threadId === threadId) found = wt;
    }
    return found;
  }

  listWorktrees(): RecordedWorktree[] {
    return [...this.worktreesByRun.values()];
  }

  async inspectWorktree(repoRoot: string, worktreePath: string, baseCommit: string): Promise<WorktreeDiffInspection> {
    return this.sandbox.inspectDiff(repoRoot, worktreePath, baseCommit);
  }

  async mergeWorktree(opts: {
    repoRoot: string;
    worktreePath: string;
    branch: string;
    commitMessage?: string;
    strategy?: MergeStrategy;
  }): Promise<MergeWorktreeResult> {
    const result = await this.sandbox.mergeWorktree(opts);
    if (result.ok) {
      for (const [key, wt] of this.worktreesByRun) {
        if (wt.worktreePath === opts.worktreePath && wt.branch === opts.branch) {
          this.worktreesByRun.delete(key);
        }
      }
    }
    return result;
  }

  async discardWorktree(opts: { repoRoot: string; worktreePath: string; branch: string }): Promise<void> {
    await this.sandbox.discardWorktree(opts);
    for (const [key, wt] of this.worktreesByRun) {
      if (wt.worktreePath === opts.worktreePath && wt.branch === opts.branch) {
        this.worktreesByRun.delete(key);
      }
    }
  }
}
