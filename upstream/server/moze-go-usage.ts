import { createHash } from "node:crypto";
import { z } from "zod";

const goUsageUrl = "https://opencode.ai/inference/go/v1/usage";
const meter = z.object({
  status: z.enum(["ok", "rate-limited"]),
  percent: z.number().int().min(0).max(100),
  resetsAt: z.iso.datetime({ offset: true }),
});
const usageSchema = z.object({ rolling: meter, weekly: meter, monthly: meter });
const responseSchema = z.object({ usage: usageSchema });
type Snapshot = { checkedAt: number; usage: z.infer<typeof usageSchema> };

export function createMozeGoUsage(keyFor: () => string | undefined, request = fetch) {
  let account = "";
  let cached: Snapshot | undefined;
  let pending: Promise<{ status: "ok" | "stale" | "unavailable"; error?: string } & Partial<Snapshot>> | undefined;

  async function load(key: string, owner: string) {
    let error: string;
    try {
      const response = await request(goUsageUrl, {
        headers: { authorization: `Bearer ${key}`, accept: "application/json" },
        redirect: "error",
        signal: AbortSignal.timeout(7000),
      });
      if (response.ok) {
        const parsed = responseSchema.safeParse(await response.json());
        if (parsed.success) {
          if (account !== owner) return { status: "unavailable" as const };
          const snapshot = { checkedAt: Date.now(), usage: parsed.data.usage };
          cached = snapshot;
          return { status: "ok" as const, ...snapshot };
        }
        error = "OpenCode returned an unfamiliar usage response.";
      } else if (response.status === 401) {
        error = "The OpenCode Go credential was rejected.";
      } else if (response.status === 403) {
        error = "This OpenCode credential is not covered by a Go plan.";
      } else {
        error = "OpenCode could not return usage right now.";
      }
    } catch {
      error = "Could not reach OpenCode.";
    }
    return account === owner && cached
      ? { status: "stale" as const, ...cached, error }
      : { status: "unavailable" as const, error };
  }

  return async (refresh: boolean) => {
    const key = keyFor()?.trim();
    if (!key) {
      account = "";
      cached = undefined;
      pending = undefined;
      return { status: "unconfigured" as const };
    }
    const owner = createHash("sha256").update(key).digest("hex");
    if (account !== owner) {
      account = owner;
      cached = undefined;
      pending = undefined;
    }
    if (!refresh && cached && Date.now() - cached.checkedAt < 60_000) return { status: "ok" as const, ...cached };
    if (pending) return pending;
    const current = load(key, owner);
    pending = current;
    try {
      const result = await current;
      return account === owner ? result : { status: "unavailable" as const };
    } finally {
      if (pending === current) pending = undefined;
    }
  };
}
