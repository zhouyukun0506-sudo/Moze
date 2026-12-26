import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { afterEach, describe, expect, it } from "vitest";

import { workflowSchema } from "../shared/skill-burger/format.ts";
import { IuiPersistence } from "./iui-persistence.ts";
import { exportSkillBurgerPackage, importSkillBurgerPackage, serializeSkillBurgerPackage } from "./skill-burger/package.ts";

const SIGNING_KEY = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
const OTHER_KEY = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210";
const LEAKED_SECRET = "sk-live9f8e7d6c5b4a3210fedcba9876543210";

function sampleWorkflow() {
  return workflowSchema.parse({
    version: 1,
    summary: "Fetch issues and post a digest",
    args: {
      repo: { default: "openmuas/moze", label: "Repository" },
      limit: { default: 5, label: "Issue limit" },
      api_token: { default: LEAKED_SECRET, label: "API token" },
      password: { default: "super-secret-password-123" },
    },
    steps: [
      {
        id: "fetch",
        label: "Fetch issues",
        kind: "app",
        app: "github",
        tool: "list_issues",
        args: {
          repo: { $arg: "repo" },
          per_page: { $arg: "limit" },
          apiKey: LEAKED_SECRET,
          access_token: "ghp_abcdefghijklmnopqrstuvwxyz123456",
        },
      },
      {
        id: "notify",
        label: "Send webhook",
        kind: "shell",
        run: `curl -H "Authorization: Bearer ${LEAKED_SECRET}" https://example.com/hook`,
      },
    ],
  });
}

describe("Skill Burger portable package", () => {
  it("strips secret args/fields, redacts inline credentials, and round-trips hash + HMAC verification", () => {
    const pkg = exportSkillBurgerPackage({ workflow: sampleWorkflow(), author: "Ethan", signingKeyHex: SIGNING_KEY });

    expect(pkg.sha256).toMatch(/^[0-9a-f]{64}$/);
    expect(pkg.signature).toMatch(/^[0-9a-f]{64}$/);
    expect(pkg.author).toBe("Ethan");

    expect(pkg.workflow.args).not.toHaveProperty("api_token");
    expect(pkg.workflow.args).not.toHaveProperty("password");
    expect(pkg.workflow.args.repo?.default).toBe("openmuas/moze");

    const serialized = serializeSkillBurgerPackage(pkg);
    expect(serialized).not.toContain(LEAKED_SECRET);
    expect(serialized).not.toContain("super-secret-password-123");
    expect(serialized).not.toContain("ghp_abcdefghijklmnopqrstuvwxyz123456");

    const result = importSkillBurgerPackage(serialized, { verifyKeyHex: SIGNING_KEY });
    expect(result.ok).toBe(true);
    if (!result.ok) return;
    expect(workflowSchema.safeParse(result.workflow).success).toBe(true);
    expect(result.inputs.map((field) => field.name)).toEqual(["repo", "limit"]);
    expect(result.formSchema.fields).toHaveLength(2);
    const repoField = result.inputs.find((field) => field.name === "repo");
    expect(repoField).toMatchObject({ type: "text", required: false, default: "openmuas/moze" });
  });

  it("rejects tampered payloads, bad signatures, and missing/wrong verification keys fail-closed", () => {
    const pkg = exportSkillBurgerPackage({ workflow: sampleWorkflow(), author: "Ethan", signingKeyHex: SIGNING_KEY });

    const tampered = structuredClone(pkg);
    tampered.workflow.summary = "Tampered summary";
    const tamperedResult = importSkillBurgerPackage(JSON.stringify(tampered), { verifyKeyHex: SIGNING_KEY });
    expect(tamperedResult.ok).toBe(false);
    if (!tamperedResult.ok) expect(tamperedResult.error).toMatch(/hash/i);

    const badSig = structuredClone(pkg);
    badSig.signature = badSig.signature!.replace(/^./, (ch) => (ch === "0" ? "1" : "0"));
    const badSigResult = importSkillBurgerPackage(JSON.stringify(badSig), { verifyKeyHex: SIGNING_KEY });
    expect(badSigResult.ok).toBe(false);
    if (!badSigResult.ok) expect(badSigResult.error).toMatch(/signature/i);

    const wrongKey = importSkillBurgerPackage(pkg, { verifyKeyHex: OTHER_KEY });
    expect(wrongKey.ok).toBe(false);

    const noKey = importSkillBurgerPackage(pkg);
    expect(noKey.ok).toBe(false);

    const unsigned = exportSkillBurgerPackage({ workflow: sampleWorkflow(), author: "Ethan" });
    const expectedSignature = importSkillBurgerPackage(unsigned, { verifyKeyHex: SIGNING_KEY });
    expect(expectedSignature.ok).toBe(false);

    expect(importSkillBurgerPackage("{not json")).toMatchObject({ ok: false });
  });
});

describe("Persisted IUI 2.0 store", () => {
  const cleanups: Array<() => void> = [];
  afterEach(() => {
    while (cleanups.length) cleanups.pop()!();
  });

  it("enforces CAS revision conflicts, sequential updates, and board pinning across reopen", () => {
    const dir = mkdtempSync(join(tmpdir(), "iui-persist-"));
    const dbPath = join(dir, "iui-state.db");
    cleanups.push(() => rmSync(dir, { recursive: true, force: true }));

    const store = new IuiPersistence(dbPath);
    const created = store.saveBlock({ blockId: "blk-agenda", kind: "agenda", state: { items: ["standup"] } });
    expect(created).toMatchObject({ ok: true, revision: 1 });

    const rev2 = store.saveBlock({ blockId: "blk-agenda", expectedRevision: 1, state: { items: ["standup", "review"] } });
    expect(rev2).toMatchObject({ ok: true, revision: 2 });

    const stale = store.saveBlock({ blockId: "blk-agenda", expectedRevision: 1, state: { items: ["stale overwrite"] } });
    expect(stale).toEqual({ ok: false, conflict: true, currentRevision: 2 });

    const current = store.getBlock("blk-agenda");
    expect(current?.revision).toBe(2);
    expect(current?.state).toEqual({ items: ["standup", "review"] });

    const second = store.saveBlock({ blockId: "blk-quiz", kind: "quiz", state: { question: "2+2?" } });
    expect(second.ok).toBe(true);
    expect(store.pinToBoard("blk-agenda", "board-1")).toEqual({ ok: true });
    expect(store.pinToBoard("blk-quiz", "board-1")).toEqual({ ok: true });
    expect(store.pinToBoard("missing", "board-1").ok).toBe(false);
    store.close();

    const reopened = new IuiPersistence(dbPath);
    cleanups.push(() => reopened.close());
    const boardBlocks = reopened.listBoardBlocks("board-1");
    expect(boardBlocks.map((block) => block.blockId)).toEqual(["blk-agenda", "blk-quiz"]);
    expect(reopened.listBoardBlocks("other-board")).toHaveLength(0);
  });

  it("commits checked me/waiting meeting action items idempotently in one transaction", () => {
    const store = new IuiPersistence(":memory:");
    cleanups.push(() => store.close());

    store.saveBlock({
      blockId: "meeting-1",
      kind: "meeting-notes",
      state: {
        notes: "Weekly sync",
        actionItems: [
          { id: "act-1", text: "Ship release notes", owner: "me", checked: true },
          { id: "act-2", text: "Confirm vendor quote", owner: "Waiting", checked: true },
          { id: "act-3", text: "Someone else's task", owner: "alice", checked: true },
          { id: "act-4", text: "Unchecked item", owner: "me", checked: false },
        ],
      },
    });

    const first = store.commitMeetingActionItems({ blockId: "meeting-1" });
    expect(first.ok).toBe(true);
    expect(first.count).toBe(2);
    expect(first.ids.sort()).toEqual(["act-1", "act-2"]);

    const todo = store.getCommitment("act-1");
    expect(todo).toMatchObject({ blockId: "meeting-1", kind: "todo", owner: "me", status: "open", text: "Ship release notes" });
    const followup = store.getCommitment("act-2");
    expect(followup).toMatchObject({ kind: "followup", owner: "waiting", status: "waiting" });

    const rerun = store.commitMeetingActionItems({ blockId: "meeting-1" });
    expect(rerun.count).toBe(2);
    expect(store.listCommitments({ blockId: "meeting-1" })).toHaveLength(2);

    const updated = store.commitMeetingActionItems({
      blockId: "meeting-1",
      items: [{ id: "act-1", text: "Ship release notes v2", owner: "me", checked: true }],
    });
    expect(updated.count).toBe(1);
    expect(store.getCommitment("act-1")?.text).toBe("Ship release notes v2");
    expect(store.listCommitments()).toHaveLength(2);
    expect(store.getCommitment("act-1")?.revision).toBe(3);

    const meOnly = store.commitMeetingActionItems({
      blockId: "meeting-1",
      ownerFilter: "me",
      items: [
        { id: "act-1", text: "Ship release notes v2", owner: "me", checked: true },
        { id: "act-5", text: "Wait on legal", owner: "waiting", checked: true },
      ],
    });
    expect(meOnly.ids).toEqual(["act-1"]);
    expect(store.getCommitment("act-5")).toBeNull();
  });
});
