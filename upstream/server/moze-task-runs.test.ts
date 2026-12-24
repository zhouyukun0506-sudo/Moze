import { afterEach, expect, it, vi } from "vitest";
import { mkdtempSync, readFileSync, rmSync, writeFileSync, statSync, chmodSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { MozeWorkbench, workbenchRoutes } from "./moze-workbench.ts";
import { deriveTaskRunHistory, localArtifactProbe, safeStepLabel, stepHasSideEffect, type ArtifactProbe } from "./moze-task-runs.ts";
import { failedTurnTool } from "../shared/failed-turn.ts";
import { PERSON_STOPPED_TURN_NAME } from "../shared/client-cancel.ts";
import type { RouteContext } from "./routes/table.ts";
import type { Message, Store } from "./store.ts";

const roots: string[] = [];
function temp() {
  const dir = mkdtempSync(join(tmpdir(), "moze-runs-"));
  roots.push(dir);
  return dir;
}
afterEach(() => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

const clean = (text: string) => text.replace(/sk-[A-Za-z0-9-]+/g, "«redacted»");

function msg(id: string, extra: Partial<Message> = {}): Message {
  return { id, at: 1000, role: "bot", kind: "activity", ...extra } as Message;
}
function req(id: string, at: number, extra: Partial<Message> = {}): Message {
  return msg(id, { at, role: "user", kind: "text", text: "Request " + id, ...extra });
}
function terminal(id: string, at: number, turnId: string, ok: boolean, extra: Partial<Message> = {}): Message {
  return msg(id, {
    at, role: "bot", kind: "text", turnId, turnSucceeded: ok, turnTerminal: true, turnCompletedAt: at + 200,
    text: "Recorded result " + id, ...extra,
  });
}
function failure(id: string, at: number, cause: string, flags: Parameters<typeof failedTurnTool>[1] = {}): Message {
  return msg(id, { at, tool: failedTurnTool(cause, flags) as Message["tool"] });
}

type Run = ReturnType<typeof deriveTaskRunHistory>["runs"][number];
function derive(path: Message[], extra: Partial<Parameters<typeof deriveTaskRunHistory>[0]> = {}) {
  return deriveTaskRunHistory({
    botId: "b", threadId: "th", path, running: false, clean,
    task: { surface: "local" }, ...extra,
  });
}
function oneRun(path: Message[], extra: Partial<Parameters<typeof deriveTaskRunHistory>[0]> = {}): Run {
  const runs = derive(path, extra).runs;
  expect(runs).toHaveLength(1);
  return runs[0]!;
}

it("derives failure summaries from recorded steps, never from reply prose", () => {
  const path = [
    req("u1", 1000),
    msg("s1", { at: 1100, turnId: "turn-old", tool: { name: "web.search", ok: true } }),
    msg("s2", { at: 1300, turnId: "turn-old", tool: { name: "web.fetch", ok: false } }),
    failure("e1", 1400, "network unreachable — fetch failed"),
    terminal("r1", 1500, "turn-old", false, { text: "The assistant guessed it completed the download." }),
    req("u2", 2000),
    msg("s3", { at: 2100, turnId: "turn-new", tool: { name: "Read", ok: true } }),
    msg("s4", { at: 2200, turnId: "turn-new", tool: { name: "Write", ok: false } }),
    failure("e2", 2300, "Your OpenAI account is out of credits (HTTP 402)", {
      limitResetsAt: 5000, text: { key: "chat.notice.usageLimitResets" },
    }),
    terminal("r2", 2500, "turn-new", false),
  ];
  const runs = derive(path).runs;
  expect(runs.map((run) => run.id)).toEqual(["turn-new", "turn-old"]);
  const [newer, older] = runs;
  expect(older).toMatchObject({
    latest: false, status: "failed", failureCategory: "network_unreachable", stepsKnown: true,
    elapsedMs: 700, executor: { device: "workspace", surface: "local" },
    retryable: false, resultVerifiable: true,
    failureAction: { id: "reconnect", route: "devices" },
  });
  expect(older!.failedStep).toMatchObject({ index: 2, label: "web.fetch", state: "failed" });
  expect(older!.lastSuccessfulStep).toMatchObject({ index: 1, label: "web.search", state: "ok" });
  expect(older!.retry.step).toMatchObject({ enabled: false, reason: "superseded" });
  expect(newer).toMatchObject({
    latest: true, status: "failed", failureCategory: "quota_exhausted", retryable: false,
    resultVerifiable: true, elapsedMs: 700,
    failureAction: { id: "quota", route: "plan" },
  });
  expect(newer!.failedStep).toMatchObject({ label: "Write", state: "failed", sideEffect: true });
  expect(newer!.lastSuccessfulStep).toMatchObject({ label: "Read" });
  expect(newer!.retry).toMatchObject({
    verifyFirst: true, reread: { enabled: true },
    step: { enabled: false }, task: { enabled: false },
  });
  expect(JSON.stringify(newer)).not.toContain("assistant guessed");
});

it("keeps missing step detail explicit instead of guessing from the cause", () => {
  const run = oneRun([
    req("u", 100),
    failure("e", 200, "network unreachable"),
    terminal("r", 300, "t", false, { text: "I think every step finished." }),
  ]);
  expect(run.steps).toEqual([]);
  expect(run.stepsKnown).toBe(false);
  expect(run.failedStep).toBeNull();
  expect(run.lastSuccessfulStep).toBeNull();
  expect(run.retry.step.enabled).toBe(false);
  expect(run.retry.task.enabled).toBe(true);
  expect(JSON.stringify(run)).not.toContain("finished");
});

it("maps each failure cause to its own action and safe retry admission", () => {
  const cases: Array<{
    name: string;
    path: Message[];
    category: Run["failureCategory"];
    action: Run["failureAction"];
    retryable: boolean;
  }> = [
    {
      name: "permission revoked",
      path: [req("u", 100), msg("s", { at: 150, turnId: "t", tool: { name: "Read", ok: false } }),
        failure("e", 200, "Permission denied (EACCES) reading the workspace folder"), terminal("r", 300, "t", false)],
      category: "permission_revoked", action: { id: "permissions", route: "app-permissions" }, retryable: false,
    },
    {
      name: "network unreachable",
      path: [req("u", 100), msg("s", { at: 150, turnId: "t", tool: { name: "web.fetch", ok: false } }),
        failure("e", 200, "fetch failed: ECONNREFUSED"), terminal("r", 300, "t", false)],
      category: "network_unreachable", action: { id: "reconnect", route: "devices" }, retryable: true,
    },
    {
      name: "model not configured",
      path: [req("u", 100), failure("e", 200, "Claude is signed out. Sign in again in Settings.", { setup: true }),
        terminal("r", 300, "t", false)],
      category: "model_not_configured", action: { id: "model", route: "ai" }, retryable: false,
    },
    {
      name: "quota exhausted",
      path: [req("u", 100), failure("e", 200, "Provider says: usage limit reached", { limitResetsAt: 999 }),
        terminal("r", 300, "t", false)],
      category: "quota_exhausted", action: { id: "quota", route: "plan" }, retryable: false,
    },
    {
      name: "file moved",
      path: [req("u", 100), failure("e", 200, "ENOENT: no such file or directory, open 'report.pdf'"),
        terminal("r", 300, "t", false)],
      category: "file_moved", action: { id: "files", route: "files" }, retryable: false,
    },
    {
      name: "user stopped",
      path: [req("u", 100), msg("s", { at: 150, turnId: "t", tool: { name: "Read", ok: true } }),
        msg("stop", { at: 200, turnId: "t", tool: { name: PERSON_STOPPED_TURN_NAME, ok: true } })],
      category: "user_stopped", action: null, retryable: true,
    },
  ];
  for (const item of cases) {
    const run = oneRun(item.path);
    expect(run.failureCategory, item.name).toBe(item.category);
    expect(run.failureAction, item.name).toEqual(item.action);
    expect(run.retryable, item.name).toBe(item.retryable);
    if (item.category === "user_stopped") {
      expect(run.status).toBe("stopped");
      expect(run.failedStep).toBeNull();
      expect(run.lastSuccessfulStep?.label).toBe("Read");
    }
  }
});

it("requires result verification before retrying side-effecting steps", () => {
  const writeRun = oneRun([
    req("u", 0),
    msg("s1", { at: 10, turnId: "t", tool: { name: "send_email", ok: false } }),
    failure("e", 20, "network unreachable while sending"),
    terminal("r", 30, "t", false),
  ]);
  expect(stepHasSideEffect("send_email")).toBe(true);
  expect(stepHasSideEffect("web.fetch")).toBe(false);
  expect(writeRun.retry.verifyFirst).toBe(true);
  expect(writeRun.retry.reread.enabled).toBe(true);
  expect(writeRun.retry.step.enabled).toBe(false);
  expect(writeRun.retry.task.enabled).toBe(false);

  const readRun = oneRun([
    req("u", 0),
    msg("s1", { at: 10, turnId: "t", tool: { name: "web.search", ok: true } }),
    msg("s2", { at: 20, turnId: "t", tool: { name: "web.fetch", ok: false } }),
    failure("e", 30, "network unreachable"),
    terminal("r", 40, "t", false),
  ]);
  expect(readRun.retry).toMatchObject({
    verifyFirst: false, reread: { enabled: true },
    step: { enabled: true }, task: { enabled: true },
  });

  const mixed = oneRun([
    req("u", 0),
    msg("s1", { at: 10, turnId: "t", tool: { name: "Write", ok: true } }),
    msg("s2", { at: 20, turnId: "t", tool: { name: "web.fetch", ok: false } }),
    failure("e", 30, "network unreachable"),
    terminal("r", 40, "t", false),
  ]);
  expect(mixed.retry.step.enabled).toBe(true);
  expect(mixed.retry.task.enabled).toBe(false);
});

it("redacts paths and credentials in steps and copies only category, steps and version", () => {
  expect(safeStepLabel("Bash --password private-value /Users/alice/private/report.pdf sk-live-123456", clean))
    .not.toContain("private-value");
  const secret = "sk-live-SECRET-1234567890";
  const run = oneRun([
    req("u", 0, { text: "Synthetic private body /Users/alice/private/secret" }),
    msg("s", { at: 10, turnId: "t", tool: {
      name: "Bash --password private-value --token " + secret + " /Users/alice/private/file.txt", ok: false,
    } }),
    failure("e", 20, "network unreachable for " + secret),
    terminal("r", 30, "t", false, { text: "Private assistant prose" }),
  ]);
  expect(run.failedStep?.label).not.toContain(secret);
  expect(run.failedStep?.label).not.toContain("/Users/alice");
  expect(run.failedStep?.label).not.toContain("private-value");
  expect(run.diagnostics.category).toBe("network_unreachable");
  expect(Object.keys(run.diagnostics).sort()).toEqual(["category", "serverVersion", "steps"]);
  expect(run.diagnostics.steps).toHaveLength(1);
  const text = JSON.stringify(run.diagnostics);
  for (const forbidden of [secret, "private-value", "/Users/alice", "Synthetic private body", "Private assistant prose", "r1"]) {
    expect(text).not.toContain(forbidden);
  }
  expect(run.diagnostics.serverVersion).toMatch(/^[0-9]+\.[0-9]+\.[0-9]+/);
});

it("keeps artifacts on their original run and distinguishes moved, offline and no-permission", () => {
  const dir = temp();
  const file = join(dir, "kept.png");
  writeFileSync(file, "fixture");
  expect(localArtifactProbe({ attachment: { kind: "image", path: file, mime: "image/png" }, message: msg("m"), runId: "t", surface: "local" })).toBe("available");
  expect(localArtifactProbe({ attachment: { kind: "image", path: join(dir, "missing.png"), mime: "image/png" }, message: msg("m"), runId: "t", surface: "local" })).toBe("moved");

  const probe: ArtifactProbe = ({ attachment }) => {
    const name = "name" in attachment && attachment.name ? attachment.name : "";
    if (name === "old.pdf") return "moved";
    if (name === "remote.png") return "offline";
    if (name === "locked.txt") return "no_permission";
    return "available";
  };
  const oldPath = [
    req("u1", 0),
    terminal("r1", 10, "turn-old", false, { attachments: [
      { kind: "image", path: "/off", mime: "image/png", fromTool: true },
      { kind: "file", path: "/off", mime: "application/pdf", name: "old.pdf" },
      { kind: "image", path: "/off", mime: "image/png", name: "remote.png" },
      { kind: "file", path: "/off", mime: "text/plain", name: "locked.txt" },
    ] as Message["attachments"] }),
  ];
  const history = deriveTaskRunHistory({
    botId: "b", threadId: "th", path: oldPath, running: false, clean, probe,
    fileRef: (m, ordinal) => "ref-" + m.id + "-" + ordinal,
  });
  const old = history.runs[0]!;
  expect(old.artifacts.map((a) => [a.name, a.status, a.ordinal])).toEqual([
    ["old.pdf", "moved", 0], ["remote.png", "offline", 1], ["locked.txt", "no_permission", 2],
  ]);
  expect(old.artifacts[0]!.ref).toBe("ref-r1-0");

  // A new run appends its own artifacts; the old run keeps its record intact.
  const combined = [...oldPath, req("u2", 100), terminal("r2", 110, "turn-new", true, { attachments: [
    { kind: "file", path: "/off", mime: "text/plain", name: "new.txt" },
  ] as Message["attachments"] })];
  const after = deriveTaskRunHistory({ botId: "b", threadId: "th", path: combined, running: false, clean, probe });
  expect(after.runs.map((r) => r.id)).toEqual(["turn-new", "turn-old"]);
  expect(after.runs[1]!.artifacts.map((a) => a.name)).toEqual(["old.pdf", "remote.png", "locked.txt"]);
  expect(after.runs[0]!.artifacts.map((a) => a.name)).toEqual(["new.txt"]);
  if (process.platform !== "win32") {
    chmodSync(file, 0o000);
    try {
      expect(localArtifactProbe({ attachment: { kind: "image", path: file, mime: "image/png" }, message: msg("m"), runId: "t", surface: "local" })).toBe("no_permission");
    } finally { chmodSync(file, 0o600); }
  }
});

function backend(path: Message[], opts: { probe?: ArtifactProbe; running?: boolean } = {}) {
  const root = temp();
  const bot = { id: "b", name: "Lab", hidden: false, modelSelection: { instanceId: "i", model: "m" },
    approvalMode: "ask", autoApprove: false, alwaysAllow: [] as string[] };
  const task = { threadId: "th", title: "Fixture task", createdAt: 1, updatedAt: 100, activity: "idle" };
  const state = { path };
  const store = {
    bots: [bot],
    tasks: () => [task],
    taskByThread: (b: string, t: string) => b === "b" && t === "th" ? task : undefined,
    activePath: () => state.path,
    messagesTail: () => null,
    projectBotForTask: () => bot,
    project: () => null,
  } as unknown as Store;
  const work = new MozeWorkbench(root, undefined, undefined, opts.probe ? { artifactProbe: opts.probe } : {});
  const call = (body: Record<string, unknown>, peer = { origin: "local" as const }) =>
    work.run(store, () => opts.running === true, { botId: "b", threadId: "th", ...body }, peer) as any;
  return { root, work, store, call, state, task, bot };
}

it("serves run records in detail, keeps older targets loadable, and resolves exact notices", async () => {
  const path = [
    req("u1", 1000),
    msg("o1", { at: 1100, turnId: "turn-old", tool: { name: "web.fetch", ok: false } }),
    failure("oe", 1200, "network unreachable"),
    terminal("or", 1300, "turn-old", false),
    req("u2", 2000),
    msg("n1", { at: 2100, turnId: "turn-new", tool: { name: "web.fetch", ok: false } }),
    failure("ne", 2200, "network unreachable"),
    terminal("nr", 2300, "turn-new", false),
  ];
  const { work, store, call, root } = backend(path);
  const detail = call({ action: "detail" });
  expect(detail.runs.map((r: Run) => r.id)).toEqual(["turn-new", "turn-old"]);
  expect(detail.runsEarlier).toBe(false);

  // An old run beyond the first message page is reported as a target, then
  // appears when history is loaded page by page.
  const filler = Array.from({ length: 105 }, (_, i) => msg("f" + i, {
    at: 3000 + i, turnId: "turn-big", tool: { name: "web.search", ok: true },
  }));
  const longPath = [
    req("u-old", 100),
    msg("old-step", { at: 110, turnId: "turn-old", tool: { name: "web.fetch", ok: false } }),
    failure("old-fail", 120, "network unreachable"),
    terminal("old-result", 130, "turn-old", false),
    req("u-big", 3000),
    ...filler,
    terminal("big-result", 3200, "turn-big", true),
  ];
  const long = backend(longPath);
  const first = long.call({ action: "detail", runId: "turn-old" });
  expect(first.events).toHaveLength(100);
  expect(first.runs.map((r: Run) => r.id)).toEqual(["turn-big"]);
  expect(first.runsEarlier).toBe(true);
  expect(first.runTarget).toEqual({ id: "turn-old", found: true, status: "failed" });
  const target = long.call({ action: "detailEvents", before: first.events[0].id, runId: "turn-old" });
  expect(target.runs.some((r: Run) => r.id === "turn-old")).toBe(true);
  expect(target.runs.find((r: Run) => r.id === "turn-old").failedStep.label).toBe("web.fetch");
  expect(target.runs.find((r: Run) => r.id === "turn-old").failureAction.route).toBe("devices");

  // Watch both turns and verify each notice resolves its own turnId and run.
  const descriptor = join(root, "bridge.json");
  writeFileSync(descriptor, JSON.stringify({ port: 12345, token: "a".repeat(64) }));
  vi.stubEnv("OMB_ANDROID_APP", "1");
  vi.stubEnv("OMB_ANDROID_BRIDGE_FILE", descriptor);
  vi.stubGlobal("fetch", vi.fn(async () => new Response("{}")));
  work.run(store, () => false, { action: "watch", botId: "b", threadId: "th", enabled: true, revision: 0 }, { origin: "local" });
  await work.settled("b", "th", "turn-old", false);
  await work.settled("b", "th", "turn-new", false);
  const list = work.run(store, () => false, { action: "list" }, { origin: "local" }) as any;
  const notices = list.notices as Array<{ id: string }>;
  expect(notices).toHaveLength(2);
  for (const notice of notices) {
    const response = call({ action: "detail", noticeId: notice.id });
    expect(response.noticeTurn.id).toBe(notice.id);
    expect(["turn-old", "turn-new"]).toContain(response.noticeTurn.turnId);
    const match = path.find((m) => m.turnId === response.noticeTurn.turnId && m.turnSucceeded === false);
    expect(match?.turnId).toBe(response.noticeTurn.turnId);
    expect(response.runs.some((r: Run) => r.id === response.noticeTurn.turnId)).toBe(true);
  }
  const turns = notices.map((n) => call({ action: "detail", noticeId: n.id }).noticeTurn.turnId);
  expect(new Set(turns)).toEqual(new Set(["turn-old", "turn-new"]));
});

it("admit safe retries once, persist the ledger, and reject unsafe or superseded ones", () => {
  const path = [
    req("u", 0),
    msg("s1", { at: 10, turnId: "t", tool: { name: "web.search", ok: true } }),
    msg("s2", { at: 20, turnId: "t", tool: { name: "web.fetch", ok: false } }),
    failure("e", 30, "network unreachable — fetch failed"),
    terminal("r", 40, "t", false),
  ];
  const f = backend(path);
  const detail = f.call({ action: "detail" });
  const run = detail.runs[0]!;
  expect(run.retryable).toBe(true);
  expect(detail.resume).toMatchObject({ expectedActiveLeafId: "r", expectedApprovalMode: "ask" });

  const reread = f.call({ action: "retryRun", runId: "t", mode: "reread", requestId: "reread-1" });
  expect(reread).toMatchObject({ mode: "reread", runId: "t", verified: true, requestId: "reread-1" });
  expect(reread.run.failedStep.label).toBe("web.fetch");
  expect(reread.continue).toBeUndefined();

  const first = f.call({ action: "retryRun", runId: "t", mode: "step", requestId: "retry-1" });
  expect(first).toMatchObject({ accepted: true, duplicate: false, mode: "step", runId: "t", requestId: "retry-1" });
  expect(first.continue).toEqual(detail.resume);
  const second = f.call({ action: "retryRun", runId: "t", mode: "step", requestId: "retry-2" });
  expect(second).toMatchObject({ accepted: true, duplicate: true, mode: "step", runId: "t", requestId: "retry-2" });
  expect(second.continue.sendId).toBe(first.continue.sendId);
  const ledgerFile = join(f.root, "moze-run-retries.json");
  const ledger = JSON.parse(readFileSync(ledgerFile, "utf8"));
  expect(ledger.entries).toHaveLength(1);
  expect(Object.keys(ledger.entries[0]).sort()).toEqual(["at", "key"]);
  expect(readFileSync(ledgerFile, "utf8")).not.toMatch(/retry-1|Fixture task|web\.fetch|network unavailable|"b"|"th"/);
  if (process.platform !== "win32") expect(statSync(ledgerFile).mode & 0o777).toBe(0o600);
  const restarted = new MozeWorkbench(f.root);
  const afterRestart = restarted.run(f.store, () => false, {
    action: "retryRun", botId: "b", threadId: "th", runId: "t", mode: "step", requestId: "retry-3",
  }, { origin: "local" }) as any;
  expect(afterRestart.duplicate).toBe(true);
  expect(afterRestart.continue.sendId).toBe(first.continue.sendId);

  // Side-effecting failed step: only read/verify is available.
  const side = backend([
    req("u", 0),
    msg("w", { at: 10, turnId: "t", tool: { name: "Write", ok: false } }),
    failure("e", 20, "network unreachable"),
    terminal("r", 30, "t", false),
  ]);
  const sideDetail = side.call({ action: "detail" });
  expect(sideDetail.runs[0].retry).toMatchObject({ verifyFirst: true, reread: { enabled: true }, step: { enabled: false }, task: { enabled: false } });
  expect(() => side.call({ action: "retryRun", runId: "t", mode: "step", requestId: "side-1" }))
    .toThrow(/重新读取结果核实/);
  expect(() => readFileSync(join(side.root, "moze-run-retries.json"), "utf8")).toThrow();

  // An older failed run after a newer attempt cannot be replayed.
  const older = backend([
    req("u1", 0), msg("a", { at: 10, turnId: "t1", tool: { name: "web.fetch", ok: false } }),
    failure("e1", 20, "network unreachable"), terminal("r1", 30, "t1", false),
    req("u2", 100), terminal("r2", 110, "t2", true),
  ]);
  const olderDetail = older.call({ action: "detail" });
  expect(olderDetail.runs.find((r: Run) => r.id === "t1").retry.step.enabled).toBe(false);
  expect(() => older.call({ action: "retryRun", runId: "t1", mode: "task", requestId: "old-1" }))
    .toThrow(/之后已有新的执行|新的执行/);

  // Blocked setting causes refuse automatic retry.
  const blocked = backend([
    req("u", 0), msg("s", { at: 10, turnId: "t", tool: { name: "web.fetch", ok: false } }),
    failure("e", 20, "Permission denied (EACCES)"), terminal("r", 30, "t", false),
  ]);
  expect(() => blocked.call({ action: "retryRun", runId: "t", mode: "step", requestId: "blocked-1" }))
    .toThrow(/恢复权限/);
});

it("keeps retry reread read-only and step/task inside beforeWrite", async () => {
  const path = [
    req("u", 0), msg("s", { at: 10, turnId: "t", tool: { name: "web.fetch", ok: false } }),
    failure("e", 20, "network unreachable"), terminal("r", 30, "t", false),
  ];
  const f = backend(path);
  const beforeWrite = vi.fn();
  const route = workbenchRoutes(f.work, f.store, () => false, beforeWrite);
  const call = async (body: Record<string, unknown>) => {
    const reply = vi.fn();
    await route({
      path: "/api/moze/workbench", method: "POST",
      req: { headers: {}, socket: { remoteAddress: "127.0.0.1" } },
      res: { setHeader: vi.fn() },
      auth: { kind: "session", scopes: ["admin"], via: "bearer", session: { label: "Moze local desktop" } },
      json: reply, readBody: async () => body,
    } as unknown as RouteContext);
    return reply.mock.calls[0]!;
  };
  expect((await call({ action: "retryRun", botId: "b", threadId: "th", runId: "t", mode: "reread" }))[1]).toBe(200);
  expect(beforeWrite).not.toHaveBeenCalled();
  expect((await call({ action: "retryRun", botId: "b", threadId: "th", runId: "t", mode: "step", requestId: "route-1" }))[1]).toBe(200);
  expect(beforeWrite).toHaveBeenCalledTimes(1);
});
