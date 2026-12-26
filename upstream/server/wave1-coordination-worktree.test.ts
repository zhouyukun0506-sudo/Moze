import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { launchVerificationServer, type VerificationServer } from "../scripts/control-omb.ts";
import { MozeWorkbench } from "./moze-workbench.ts";
import { CwdWriteConflictError, TurnCwdCoordinator } from "./runtime/cwd-isolation.ts";
import { Store } from "./store.ts";

let fx: VerificationServer | null = null;

afterEach(async () => {
  if (fx) {
    await fx.close();
    fx = null;
  }
});

function initTempGitRepo(): string {
  const dir = mkdtempSync(join(tmpdir(), "moze-wave1-repo-"));
  const git = (...args: string[]) =>
    execFileSync("git", args, {
      cwd: dir,
      encoding: "utf8",
      env: {
        ...process.env,
        GIT_AUTHOR_NAME: "Moze Test",
        GIT_AUTHOR_EMAIL: "test@moze.invalid",
        GIT_COMMITTER_NAME: "Moze Test",
        GIT_COMMITTER_EMAIL: "test@moze.invalid",
      },
    });
  git("init");
  git("config", "user.name", "Moze Test");
  git("config", "user.email", "test@moze.invalid");
  writeFileSync(join(dir, "README.md"), "base line\n", "utf8");
  git("add", "README.md");
  git("commit", "-m", "initial commit");
  return dir;
}

describe("Wave 1: real multi-bot coordination & production CWD/worktree isolation", () => {
  it("runs two real bots (writer + reviewer) on /api/moze/workbench with distinct threads and releases object lock", async () => {
    fx = await launchVerificationServer();
    const origin = new URL(fx.info.url).origin;
    const api = async (path: string, body?: unknown) => {
      const res = await fetch(new URL(path, fx!.info.url), {
        method: body !== undefined ? "POST" : "GET",
        headers: { "content-type": "application/json", origin },
        body: body !== undefined ? JSON.stringify(body) : undefined,
        signal: AbortSignal.timeout(20_000),
      });
      return { status: res.status, data: await res.json() as Record<string, any> };
    };

    const caps = await api("/api/moze/v1/capabilities");
    expect(caps.status).toBe(200);
    expect(caps.data.capabilities.worktreeSandbox).toBe(true);
    expect(caps.data.capabilities.workbenchCoordinate).toBe(true);

    const botA = (await api("/api/bots", { name: "WriterBot" })).data.bot;
    const botB = (await api("/api/bots", { name: "ReviewerBot" })).data.bot;

    const started = await api("/api/moze/workbench", {
      action: "coordinate",
      request: "draft the wave1 summary note",
      objectId: "wave1-doc-1",
      writerRoleId: botA.id,
      writerBotId: botA.id,
      reviewerBotId: botB.id,
      runId: "wave1-coord-1",
    });
    expect(started.status).toBe(200);
    expect(started.data.executionMode).toBe("real_bots");
    expect(started.data.status).toBe("accepted");

    let finalState = started.data;
    const deadline = Date.now() + 25_000;
    while (Date.now() < deadline && (finalState.status === "accepted" || finalState.status === "running")) {
      await new Promise((r) => setTimeout(r, 150));
      finalState = (await api("/api/moze/workbench", { action: "coordinateStatus", runId: "wave1-coord-1" })).data;
    }

    expect(finalState.status).toBe("completed");
    expect(finalState.executionMode).toBe("real_bots");
    expect(finalState.subtasks[0].botId).toBe(botA.id);
    expect(finalState.subtasks[0].threadId).toBeTruthy();
    expect(finalState.subtasks[0].status).toBe("completed");
    expect(finalState.subtasks[0].output).toContain("hello from fake claude");
    expect(finalState.subtasks[1].botId).toBe(botB.id);
    expect(finalState.subtasks[1].threadId).toBeTruthy();
    expect(finalState.subtasks[1].threadId).not.toBe(finalState.subtasks[0].threadId);
    expect(finalState.subtasks[1].status).toBe("completed");
    expect(finalState.subtasks[1].output).toContain("hello from fake claude");

    // Lock must be released after completion so the same objectId accepts a new runId.
    const second = await api("/api/moze/workbench", {
      action: "coordinate",
      request: "second wave1 pass",
      objectId: "wave1-doc-1",
      writerRoleId: botA.id,
      writerBotId: botA.id,
      reviewerBotId: botB.id,
      runId: "wave1-coord-2",
    });
    expect(second.status).toBe(200);
    let secondFinal = second.data;
    while (Date.now() < deadline && (secondFinal.status === "accepted" || secondFinal.status === "running")) {
      await new Promise((r) => setTimeout(r, 150));
      secondFinal = (await api("/api/moze/workbench", { action: "coordinateStatus", runId: "wave1-coord-2" })).data;
    }
    expect(secondFinal.status).toBe("completed");
  }, 45_000);

  it("never fabricates a passing review when writer or reviewer fails, and marks local fallback honestly", async () => {
    const dir = mkdtempSync(join(tmpdir(), "moze-wave1-wb-"));
    try {
      const fakeStore = {
        bots: [
          { id: "bot-w", name: "Writer", hidden: false },
          { id: "bot-r", name: "Reviewer", hidden: false },
        ],
      } as unknown as Store;

      const reviewerCalled: string[] = [];
      const wbWriterFail = new MozeWorkbench(dir, () => undefined, undefined, {
        coordinateExecutor: {
          runSubtask: async (input) => {
            if (input.role === "reviewer") reviewerCalled.push(input.botId);
            return { ok: false, botId: input.botId, botName: "Writer", threadId: "t-w", output: "", error: "boom" };
          },
        },
      });
      await wbWriterFail.run(fakeStore, () => false, {
        action: "coordinate",
        request: "fail writer",
        objectId: "doc-fail-1",
        writerRoleId: "bot-w",
        runId: "run-fail-1",
      }, { origin: "host", device: "local" });
      await new Promise((r) => setTimeout(r, 40));
      const failStatus = await wbWriterFail.run(fakeStore, () => false, {
        action: "coordinateStatus",
        runId: "run-fail-1",
      }, { origin: "host", device: "local" }) as Record<string, any>;
      expect(failStatus.status).toBe("failed");
      expect(failStatus.subtasks[0].status).toBe("failed");
      expect(failStatus.subtasks[1].status).toBe("skipped");
      expect(reviewerCalled).toHaveLength(0);

      const wbReviewFail = new MozeWorkbench(dir, () => undefined, undefined, {
        coordinateExecutor: {
          runSubtask: async (input) => {
            if (input.role === "writer") {
              return { ok: true, botId: input.botId, botName: "Writer", threadId: "t-w", output: "real draft" };
            }
            return { ok: false, botId: input.botId, botName: "Reviewer", threadId: "t-r", output: "", error: "review denied" };
          },
        },
      });
      await wbReviewFail.run(fakeStore, () => false, {
        action: "coordinate",
        request: "fail reviewer",
        objectId: "doc-fail-2",
        writerRoleId: "bot-w",
        runId: "run-fail-2",
      }, { origin: "host", device: "local" });
      await new Promise((r) => setTimeout(r, 40));
      const revFailStatus = await wbReviewFail.run(fakeStore, () => false, {
        action: "coordinateStatus",
        runId: "run-fail-2",
      }, { origin: "host", device: "local" }) as Record<string, any>;
      expect(revFailStatus.status).toBe("failed");
      expect(revFailStatus.subtasks[0].status).toBe("completed");
      expect(revFailStatus.subtasks[1].status).toBe("failed");

      const wbDraftOnly = new MozeWorkbench(dir, () => undefined, undefined);
      await wbDraftOnly.run(fakeStore, () => false, {
        action: "coordinate",
        request: "offline draft",
        objectId: "doc-draft-1",
        writerRoleId: "bot-w",
        runId: "run-draft-1",
      }, { origin: "host", device: "local" });
      await new Promise((r) => setTimeout(r, 40));
      const draftStatus = await wbDraftOnly.run(fakeStore, () => false, {
        action: "coordinateStatus",
        runId: "run-draft-1",
      }, { origin: "host", device: "local" }) as Record<string, any>;
      expect(draftStatus.executionMode).toBe("local_draft");
      expect(draftStatus.status).toBe("completed_local_draft");
      expect(draftStatus.subtasks[1].status).toBe("skipped");
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("isolates concurrent writers on the same Git repo via worktrees and rejects non-git contention", async () => {
    const repo = initTempGitRepo();
    const nonGit = mkdtempSync(join(tmpdir(), "moze-wave1-nongit-"));
    const coordinator = new TurnCwdCoordinator();
    try {
      const a = await coordinator.acquire({ cwd: repo, botId: "bot-a", threadId: "t-a", runId: "r-a" });
      expect(a.isolated).toBe(false);
      expect(a.effectiveCwd).toBe(repo);

      // Concurrent writer B targeting same Git repo gets an isolated worktree.
      const b = await coordinator.acquire({ cwd: repo, botId: "bot-b", threadId: "t-b", runId: "r-b" });
      expect(b.isolated).toBe(true);
      expect(b.worktree).toBeDefined();
      expect(b.effectiveCwd).not.toBe(repo);
      expect(existsSync(b.effectiveCwd)).toBe(true);

      // Write inside isolated worktree B without disturbing main repo A.
      writeFileSync(join(b.effectiveCwd, "from-b.txt"), "hello from worktree B\n", "utf8");
      expect(existsSync(join(repo, "from-b.txt"))).toBe(false);

      const inspected = await coordinator.inspectWorktree(b.repoRoot!, b.worktree!.worktreePath, b.worktree!.baseCommit);
      expect(inspected.uncommittedFiles).toContain("from-b.txt");

      b.release();
      a.release();

      // Merge worktree B into main repo and verify the file lands cleanly.
      const merged = await coordinator.mergeWorktree({
        repoRoot: b.repoRoot!,
        worktreePath: b.worktree!.worktreePath,
        branch: b.worktree!.branch,
        commitMessage: "merge isolated worktree B",
      });
      expect(merged.ok).toBe(true);
      expect(readFileSync(join(repo, "from-b.txt"), "utf8")).toBe("hello from worktree B\n");

      // Non-git directory contention throws 409 CwdWriteConflictError.
      const ng1 = await coordinator.acquire({ cwd: nonGit, botId: "bot-a", threadId: "t-1", runId: "ng-1" });
      await expect(
        coordinator.acquire({ cwd: nonGit, botId: "bot-b", threadId: "t-2", runId: "ng-2" }),
      ).rejects.toBeInstanceOf(CwdWriteConflictError);
      ng1.release();
    } finally {
      rmSync(repo, { recursive: true, force: true });
      rmSync(nonGit, { recursive: true, force: true });
    }
  });
});
