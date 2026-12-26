import { describe, expect, it } from "vitest";
import { acpVariantOption } from "./config-options.ts";
import { kimiAcpSupport } from "./kimi.ts";

const probedSessionNew = {
  sessionId: "sess-1",
  configOptions: [
    {
      type: "select", id: "model", name: "Model", category: "model", currentValue: "kimi-code/k3.2-flash",
      options: [{ value: "kimi-code/k3.2-flash", name: "K3.2 Flash" }, { value: "kimi-code/k3-256k", name: "K3-256k" }],
    },
    {
      type: "select", id: "thinking", name: "Thinking", category: "thought_level", currentValue: "high",
      options: [{ value: "low", name: "Thinking Low" }, { value: "high", name: "Thinking High" }, { value: "max", name: "Thinking Max" }],
    },
  ],
};

describe("Kimi thinking budget and context variants", () => {
  it("exposes Kimi thinking low/high/max via Moze variant picker so users can choose low token budget", () => {
    expect(kimiAcpSupport.modelVariants).toBe(true);
    const option = acpVariantOption(probedSessionNew);
    expect(option?.configId).toBe("thinking");
    expect(option?.options.map((o) => o.id)).toEqual(["low", "high", "max"]);
    expect(option?.currentValue).toBe("high");
  });

  it("keeps model selection on the model config option", () => {
    expect(kimiAcpSupport.selectModel?.configId).toBe("model");
    expect(kimiAcpSupport.resolveTurnModel?.("kimi-code/k3-256k", {}, { default: "kimi-code/k3-256k", options: [] })).toBe("kimi-code/k3-256k");
  });
});
