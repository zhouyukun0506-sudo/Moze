import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { CwdWriteLockRegistry, GitWorktreeSandbox } from "./worktree-sandbox.ts";

const git = (cwd: string, ...args: string[]): string =>
  execFileSync("git", args, { cwd, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] }).trim();

const tempDirs: string[] = [];

function makeTempDir(prefix: string): string {
  const dir = mkdtempSync(join(tmpdir(), prefix));
  tempDirs.push(dir);
  return dir;
}

function initRepo(): string {
  const dir = realpathSync(makeTempDir("moze-wt-repo-"));
  git(dir, "init", "-q", "-b", "main");
  git(dir, "config", "user.email", "test@moze.local");
  git(dir, "config", "user.name", "Moze Test");
  writeFileSync(join(dir, "README.md"), "base\n");
  writeFileSync(join(dir, "shared.txt"), "line1\nline2\nline3\n");
  git(dir, "add", ".");
  git(dir, "commit", "-qm", "initial");
  return dir;
}

afterEach(() => {
  while (tempDirs.length) {
    const dir = tempDirs.pop()!;
    rmSync(dir, { recursive: true, force: true });
  }
});

describe("CwdWriteLockRegistry", () => {
  it("enforces exclusive acquisition, contention, and release per canonical cwd", () => {
    const repo = initRepo();
    const registry = new CwdWriteLockRegistry();

    const first = registry.acquire(repo, "agent-a");
    expect(first.ok).toBe(true);
    if (!first.ok) throw new Error("expected lease");

    const second = registry.acquire(`${repo}/`, "agent-b");
    expect(second.ok).toBe(false);
    if (second.ok) throw new Error("expected contention");
    expect(second.holderId).toBe("agent-a");
    expect(second.expiresAt).toBe(first.expiresAt);

    const link = join(makeTempDir("moze-wt-link-"), "repo-link");
    symlinkSync(repo, link);
    expect(registry.acquire(link, "agent-c").ok).toBe(false);

    expect(registry.release(repo, "wrong-lease")).toBe(false);
    expect(registry.release(repo, first.leaseId)).toBe(true);
    expect(registry.acquire(repo, "agent-b").ok).toBe(true);
    expect(registry.activeLeases()).toHaveLength(1);
  });

  it("expires crashed holders via TTL and supports renew", () => {
    let now = 1_000_000;
    const registry = new CwdWriteLockRegistry({ now: () => now });
    const a = registry.acquire("/tmp/repo-x", "crashed-agent", 1000);
    if (!a.ok) throw new Error("expected lease");

    now += 900;
    expect(registry.acquire("/tmp/repo-x", "other").ok).toBe(false);

    const renewed = registry.renew("/tmp/repo-x", a.leaseId, 2000);
    expect(renewed.ok).toBe(true);
    now += 1500;
    expect(registry.activeLeases()).toHaveLength(1);

    now += 501;
    expect(registry.activeLeases()).toHaveLength(0);
    expect(registry.renew("/tmp/repo-x", a.leaseId)).toEqual({ ok: false });

    const b = registry.acquire("/tmp/repo-x", "healthy-agent");
    expect(b.ok).toBe(true);
    if (!b.ok) throw new Error("expected ok lease");
    expect(registry.acquire("/tmp/repo-x", "late").ok).toBe(false);
    expect(registry.renew("/tmp/repo-x", b.leaseId, 500).ok).toBe(true);
  });

  it("locks distinct cwds independently", () => {
    const r1 = initRepo();
    const r2 = initRepo();
    const registry = new CwdWriteLockRegistry();
    expect(registry.acquire(r1, "a").ok).toBe(true);
    expect(registry.acquire(r2, "b").ok).toBe(true);
    expect(registry.activeLeases()).toHaveLength(2);
  });
});

describe("GitWorktreeSandbox", () => {
  it("detects git repositories", async () => {
    const repo = initRepo();
    const plain = makeTempDir("moze-plain-");
    const sandbox = new GitWorktreeSandbox();
    expect(await sandbox.isGitRepository(repo)).toBe(true);
    expect(await sandbox.isGitRepository(plain)).toBe(false);
  });

  it("rejects invalid agentId/runId with zero side effects", async () => {
    const repo = initRepo();
    const sandbox = new GitWorktreeSandbox();
    for (const bad of ["../escape", "a;rm -rf", "a b", "a/b", "", "x".repeat(49), "$(id)", "héllo"]) {
      await expect(sandbox.allocateWorktree({ repoRoot: repo, runId: "run1", agentId: bad })).rejects.toThrow(/Invalid agentId/);
      await expect(sandbox.allocateWorktree({ repoRoot: repo, runId: bad, agentId: "agent1" })).rejects.toThrow(/Invalid runId/);
    }
    expect(existsSync(join(repo, ".moze-worktrees"))).toBe(false);
    expect(git(repo, "branch", "--list", "moze-wt/*")).toBe("");
  });

  it("runs two concurrent agent worktrees on disjoint files and merges both cleanly", async () => {
    const repo = initRepo();
    const sandbox = new GitWorktreeSandbox();

    const [wtA, wtB] = await Promise.all([
      sandbox.allocateWorktree({ repoRoot: repo, runId: "run1", agentId: "agentA" }),
      sandbox.allocateWorktree({ repoRoot: repo, runId: "run1", agentId: "agentB" }),
    ]);

    expect(wtA.branch).toBe("moze-wt/run1/agentA");
    expect(wtA.worktreePath).toBe(join(repo, ".moze-worktrees", "run1-agentA"));
    expect(wtA.baseCommit).toBe(git(repo, "rev-parse", "HEAD"));

    writeFileSync(join(wtA.worktreePath, "alpha.txt"), "alpha from A\n");
    writeFileSync(join(wtB.worktreePath, "beta.txt"), "beta from B\n");
    writeFileSync(join(wtB.worktreePath, "README.md"), "base\nbeta section\n");

    const diffA = await sandbox.inspectDiff(repo, wtA.worktreePath, wtA.baseCommit);
    expect(diffA.changedFiles).toContain("alpha.txt");
    expect(diffA.uncommittedFiles).toContain("alpha.txt");
    expect(diffA.conflictPreview.hasConflicts).toBe(false);

    const mergeA = await sandbox.mergeWorktree({ repoRoot: repo, worktreePath: wtA.worktreePath, branch: wtA.branch });
    expect(mergeA.ok).toBe(true);
    expect(existsSync(wtA.worktreePath)).toBe(false);

    const diffB = await sandbox.inspectDiff(repo, wtB.worktreePath, wtB.baseCommit);
    expect(diffB.committedStat).toBe("");
    expect(diffB.uncommittedStat).toContain("README.md");
    expect(diffB.conflictPreview.hasConflicts).toBe(false);

    const mergeB = await sandbox.mergeWorktree({
      repoRoot: repo, worktreePath: wtB.worktreePath, branch: wtB.branch, commitMessage: "agent B changes",
    });
    expect(mergeB.ok).toBe(true);

    expect(readFileSync(join(repo, "alpha.txt"), "utf8")).toBe("alpha from A\n");
    expect(readFileSync(join(repo, "beta.txt"), "utf8")).toBe("beta from B\n");
    expect(readFileSync(join(repo, "README.md"), "utf8")).toBe("base\nbeta section\n");
    expect(git(repo, "status", "--porcelain")).toBe("");
    expect(git(repo, "branch", "--list", "moze-wt/*")).toBe("");
    expect(git(repo, "log", "--merges", "--oneline")).not.toBe("");
  });

  it("detects overlapping-file conflicts, aborts safely, and keeps main clean", async () => {
    const repo = initRepo();
    const sandbox = new GitWorktreeSandbox();

    const wtA = await sandbox.allocateWorktree({ repoRoot: repo, runId: "run2", agentId: "writerA" });
    const wtB = await sandbox.allocateWorktree({ repoRoot: repo, runId: "run2", agentId: "writerB" });

    writeFileSync(join(wtA.worktreePath, "shared.txt"), "line1\nFROM A\nline3\n");
    writeFileSync(join(wtB.worktreePath, "shared.txt"), "line1\nFROM B\nline3\n");

    git(wtA.worktreePath, "add", "shared.txt");
    git(wtA.worktreePath, "commit", "-qm", "A edits shared");

    const mergeA = await sandbox.mergeWorktree({ repoRoot: repo, worktreePath: wtA.worktreePath, branch: wtA.branch });
    expect(mergeA.ok).toBe(true);

    const previewB = await sandbox.inspectDiff(repo, wtB.worktreePath, wtB.baseCommit);
    expect(previewB.conflictPreview.hasConflicts).toBe(true);
    expect(previewB.conflictPreview.conflictFiles).toContain("shared.txt");

    const mainHeadBefore = git(repo, "rev-parse", "HEAD");
    const mergeB = await sandbox.mergeWorktree({ repoRoot: repo, worktreePath: wtB.worktreePath, branch: wtB.branch });
    expect(mergeB.ok).toBe(false);
    if (mergeB.ok) throw new Error("expected conflict");
    expect(mergeB.conflictFiles).toContain("shared.txt");

    expect(git(repo, "rev-parse", "HEAD")).toBe(mainHeadBefore);
    expect(git(repo, "status", "--porcelain")).toBe("");
    expect(readFileSync(join(repo, "shared.txt"), "utf8")).toBe("line1\nFROM A\nline3\n");
    expect(existsSync(wtB.worktreePath)).toBe(true);

    await sandbox.discardWorktree({ repoRoot: repo, worktreePath: wtB.worktreePath, branch: wtB.branch });
    expect(existsSync(wtB.worktreePath)).toBe(false);
    expect(git(repo, "branch", "--list", "moze-wt/run2/*")).toBe("");
  });

  it("refuses to merge into a dirty target repo and supports squash strategy", async () => {
    const repo = initRepo();
    const sandbox = new GitWorktreeSandbox();

    const dirtyWt = await sandbox.allocateWorktree({ repoRoot: repo, runId: "run3", agentId: "squashy" });
    writeFileSync(join(dirtyWt.worktreePath, "squashed.txt"), "squash me\n");

    writeFileSync(join(repo, "uncommitted-local.txt"), "keep me safe\n");
    const dirtyMerge = await sandbox.mergeWorktree({
      repoRoot: repo, worktreePath: dirtyWt.worktreePath, branch: dirtyWt.branch, strategy: "squash",
    });
    expect(dirtyMerge.ok).toBe(false);

    rmSync(join(repo, "uncommitted-local.txt"));
    const squashMerge = await sandbox.mergeWorktree({
      repoRoot: repo, worktreePath: dirtyWt.worktreePath, branch: dirtyWt.branch, strategy: "squash",
    });
    expect(squashMerge.ok).toBe(true);
    expect(readFileSync(join(repo, "squashed.txt"), "utf8")).toBe("squash me\n");
    expect(git(repo, "status", "--porcelain")).toBe("");
  });

  it("discardWorktree removes only managed worktrees and deletes their branch", async () => {
    const repo = initRepo();
    const sandbox = new GitWorktreeSandbox();
    const wt = await sandbox.allocateWorktree({ repoRoot: repo, branchBase: "HEAD", runId: "run_4", agentId: "bot-1" });

    writeFileSync(join(wt.worktreePath, "scratch.txt"), "untracked work\n");
    await sandbox.discardWorktree({ repoRoot: repo, worktreePath: wt.worktreePath, branch: wt.branch });

    expect(existsSync(wt.worktreePath)).toBe(false);
    expect(existsSync(join(repo, "README.md"))).toBe(true);
    expect(git(repo, "branch", "--list", wt.branch)).toBe("");

    await expect(sandbox.discardWorktree({ repoRoot: repo, worktreePath: repo, branch: "main" })).rejects.toThrow(/outside/);
    expect(existsSync(join(repo, "README.md"))).toBe(true);
  });
});
