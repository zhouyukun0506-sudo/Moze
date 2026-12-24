// Upgrade compatibility for synthetic 504 / 505 data samples. No real user data.
import { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { beforeEach, describe, expect, it } from "vitest";

import { DATA_DIR } from "./config.ts";
import { DATA_FORMAT, DATA_FORMAT_FILE, DataFormatError, checkDataFormat, readDataFormat, stampDataFormat } from "./data-format.ts";
import { closeMessageDb } from "./message-db.ts";
import { Store } from "./store.ts";

const selection = () => ({ instanceId: "claude", model: "claude-sonnet-5" });
const menu = (i: number) => ({ instanceId: "claude", model: `claude-sonnet-${i}` });

beforeEach(() => {
  closeMessageDb();
  rmSync(DATA_DIR, { recursive: true, force: true });
});

function sample(): { botId: string; threadId: string; userText: string; replyText: string } {
  const store = new Store(selection);
  const bot = store.createBot({ name: "Synthetic legacy bot" });
  const user = store.appendMessage(bot.threadId, { role: "user", kind: "text", text: "draft: keep my 504 note", sendId: "send-504-0001" });
  const reply = store.appendMessage(bot.threadId, { role: "bot", kind: "text", text: "504 answer with attachment",
    attachments: [{ kind: "file", name: "report.txt", mime: "text/plain", path: "/api/attachments/synthetic-504.txt", size: 12 }] });
  // Preference-like config sample.
  writeFileSync(join(DATA_DIR, "config.json"), JSON.stringify({ features: { showToolCalls: true }, language: "zh", theme: "dark" }));
  return { botId: bot.id, threadId: bot.threadId, userText: user.text ?? "", replyText: reply.text ?? "" };
}

describe("504/505 synthetic data upgrades to 506", () => {
  it("opens a 504 sample without losing conversations, message history, attachment references or preferences", () => {
    const original = sample();
    const botsFile = join(DATA_DIR, "bots.json");
    const bots = JSON.parse(readFileSync(botsFile, "utf8"));
    for (const bot of bots) { delete bot.soul; delete bot.soulHash; bot.busy = true; }
    writeFileSync(botsFile, JSON.stringify(bots));
    writeFileSync(join(DATA_DIR, DATA_FORMAT_FILE), JSON.stringify({ format: 1, writtenBy: "0.5.4", writtenAt: "2026-12-15T00:00:00.000Z" }));
    const configBefore = readFileSync(join(DATA_DIR, "config.json"), "utf8");

    closeMessageDb();
    const upgraded = new Store((i) => menu(i));
    expect(upgraded.bot(original.botId)?.name).toBe("Synthetic legacy bot");
    expect(upgraded.bot(original.botId)?.busy).toBe(false);
    const messages = upgraded.messagesFor(original.threadId);
    expect(messages.map((m) => m.text)).toContain(original.userText);
    expect(messages.map((m) => m.text)).toContain(original.replyText);
    expect(messages.find((m) => m.sendId === "send-504-0001")?.text).toBe(original.userText);
    expect(messages.find((m) => m.text === original.replyText)?.attachments?.[0]).toMatchObject({ name: "report.txt", path: "/api/attachments/synthetic-504.txt" });
    expect(readFileSync(join(DATA_DIR, "config.json"), "utf8")).toBe(configBefore);
    expect(() => checkDataFormat(DATA_DIR, "0.5.6")).not.toThrow();
  });

  it("opens a 505 format-2 sample and preserves pending send ledger rows across restart", () => {
    const original = sample();
    writeFileSync(join(DATA_DIR, DATA_FORMAT_FILE), JSON.stringify({ format: 2, writtenBy: "0.5.5", writtenAt: "2026-12-17T00:00:00.000Z" }));
    closeMessageDb();
    const reopened = new Store(selection);
    expect(reopened.bot(original.botId)?.threadId).toBe(original.threadId);
    expect(reopened.messagesFor(original.threadId).find((m) => m.sendId === "send-504-0001")?.text).toBe(original.userText);
    const again = new Store(selection);
    expect(again.messagesFor(original.threadId).length).toBeGreaterThanOrEqual(2);
    expect(again.messagesFor(original.threadId).map((m) => m.text)).toContain(original.replyText);
  });

  it("does not silently reinitialize when migration marker is interrupted, unreadable or from a newer version", () => {
    const original = sample();
    const marker = join(DATA_DIR, DATA_FORMAT_FILE);
    const botsBefore = readFileSync(join(DATA_DIR, "bots.json"), "utf8");
    // Interrupted write: marker empty/NUL-filled. Format 2 must refuse and leave bytes untouched.
    const broken = "\u0000\u0000\u0000";
    writeFileSync(marker, broken);
    expect(() => checkDataFormat(DATA_DIR, "0.5.6")).toThrow(DataFormatError);
    expect(readFileSync(marker, "utf8")).toBe(broken);
    expect(readFileSync(join(DATA_DIR, "bots.json"), "utf8")).toBe(botsBefore);
    // Failed marker write leaves no partial marker; retry after the write recovers.
    rmSync(marker, { force: true });
    expect(() => stampDataFormat(DATA_DIR, "0.5.6", DATA_FORMAT, () => { throw new Error("disk full"); })).toThrow();
    expect(existsSync(marker)).toBe(false);
    // Retry with working write succeeds and repeated start keeps the same marker.
    stampDataFormat(DATA_DIR, "0.5.6");
    const marked = readDataFormat(DATA_DIR);
    expect(marked?.writtenBy).toBe("0.5.6");
    stampDataFormat(DATA_DIR, "0.5.6");
    expect(readDataFormat(DATA_DIR)).toEqual(marked);
    // Newer format refuses and changes nothing.
    writeFileSync(marker, JSON.stringify({ format: 3, writtenBy: "0.7.0", writtenAt: "2027-01-01T00:00:00.000Z" }));
    const newer = readFileSync(marker, "utf8");
    expect(() => checkDataFormat(DATA_DIR, "0.5.6")).toThrow(DataFormatError);
    expect(readFileSync(marker, "utf8")).toBe(newer);
    expect(new Store(selection).bot(original.botId)?.id).toBe(original.botId);
  });
});
