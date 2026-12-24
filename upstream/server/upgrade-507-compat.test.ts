// Upgrade compatibility for synthetic 506 data samples opened by 507. No real user data.
import { existsSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { beforeEach, describe, expect, it } from "vitest";

import { DATA_DIR } from "./config.ts";
import { DATA_FORMAT, DATA_FORMAT_FILE, DataFormatError, checkDataFormat, readDataFormat, stampDataFormat } from "./data-format.ts";
import { closeMessageDb } from "./message-db.ts";
import { Store } from "./store.ts";

const selection = () => ({ instanceId: "claude", model: "claude-sonnet-5" });
const menu = (i: number) => ({ instanceId: "claude", model: "claude-sonnet-" + i });

beforeEach(() => {
  closeMessageDb();
  rmSync(DATA_DIR, { recursive: true, force: true });
});

function sample(): { botId: string; threadId: string; userText: string; replyText: string } {
  const store = new Store(selection);
  const bot = store.createBot({ name: "Synthetic 506 bot" });
  const user = store.appendMessage(bot.threadId, { role: "user", kind: "text", text: "draft: keep my 506 note", sendId: "send-506-0001" });
  const reply = store.appendMessage(bot.threadId, { role: "bot", kind: "text", text: "506 answer with an artifact",
    attachments: [{ kind: "file", name: "report-506.txt", mime: "text/plain", path: "/api/attachments/synthetic-506.txt", size: 12 }] });
  writeFileSync(join(DATA_DIR, "config.json"), JSON.stringify({ features: { showToolCalls: false }, language: "zh", theme: "light" }));
  return { botId: bot.id, threadId: bot.threadId, userText: user.text ?? "", replyText: reply.text ?? "" };
}

describe("506 synthetic data upgrades to 507", () => {
  it("opens a 506 format-2 sample preserving conversations, attachment references and preferences", () => {
    const original = sample();
    const configBefore = readFileSync(join(DATA_DIR, "config.json"), "utf8");
    writeFileSync(join(DATA_DIR, DATA_FORMAT_FILE), JSON.stringify({ format: 2, writtenBy: "0.5.6", writtenAt: "2026-12-18T00:00:00.000Z" }));
    closeMessageDb();

    expect(() => checkDataFormat(DATA_DIR, "0.5.7")).not.toThrow();
    const upgraded = new Store((i) => menu(i));
    expect(upgraded.bot(original.botId)?.name).toBe("Synthetic 506 bot");
    const messages = upgraded.messagesFor(original.threadId);
    expect(messages.map((m) => m.text)).toContain(original.userText);
    expect(messages.map((m) => m.text)).toContain(original.replyText);
    expect(messages.find((m) => m.sendId === "send-506-0001")?.text).toBe(original.userText);
    expect(messages.find((m) => m.text === original.replyText)?.attachments?.[0]).toMatchObject({ name: "report-506.txt", path: "/api/attachments/synthetic-506.txt" });
    expect(readFileSync(join(DATA_DIR, "config.json"), "utf8")).toBe(configBefore);

    // Repeated starts (and a second open after restart) keep the same data.
    closeMessageDb();
    const reopened = new Store(selection);
    expect(reopened.bot(original.botId)?.threadId).toBe(original.threadId);
    expect(reopened.messagesFor(original.threadId).map((m) => m.text)).toContain(original.replyText);
  });

  it("stamps 507 once, recovers after an interrupted marker write and rejects a newer format", () => {
    const original = sample();
    const marker = join(DATA_DIR, DATA_FORMAT_FILE);
    rmSync(marker, { force: true });
    stampDataFormat(DATA_DIR, "0.5.7");
    const marked = readDataFormat(DATA_DIR);
    expect(marked?.writtenBy).toBe("0.5.7");
    expect(marked?.format).toBe(DATA_FORMAT.writes);
    // Repeated startup does not rewrite or lose the marker.
    stampDataFormat(DATA_DIR, "0.5.7");
    expect(readDataFormat(DATA_DIR)).toEqual(marked);
    expect(new Store(selection).bot(original.botId)?.id).toBe(original.botId);

    // Interrupted marker bytes are refused and left exactly as found.
    for (const broken of ["", "\u0000\u0000\u0000", "{not-json"]) {
      writeFileSync(marker, broken);
      expect(() => checkDataFormat(DATA_DIR, "0.5.7")).toThrow(DataFormatError);
      expect(readFileSync(marker, "utf8")).toBe(broken);
    }
    // Failed marker write leaves no partial marker; a later retry recovers.
    rmSync(marker, { force: true });
    expect(() => stampDataFormat(DATA_DIR, "0.5.7", DATA_FORMAT, () => { throw new Error("disk full"); })).toThrow();
    expect(existsSync(marker)).toBe(false);
    stampDataFormat(DATA_DIR, "0.5.7");
    expect(readDataFormat(DATA_DIR)?.writtenBy).toBe("0.5.7");

    // A newer format marker is refused without alteration or silent reset.
    writeFileSync(marker, JSON.stringify({ format: 3, writtenBy: "0.8.0", writtenAt: "2027-06-01T00:00:00.000Z" }));
    const newer = readFileSync(marker, "utf8");
    expect(() => checkDataFormat(DATA_DIR, "0.5.7")).toThrow(DataFormatError);
    expect(readFileSync(marker, "utf8")).toBe(newer);
    expect(new Store(selection).bot(original.botId)?.id).toBe(original.botId);
  });
});
