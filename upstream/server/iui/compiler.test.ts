import assert from "node:assert/strict";
import { test } from "node:test";
import {
  analyzeExpression,
  compileIuiResponse,
  compileStreamingAnswerPrefix,
  detectDerivedCycles,
  IUI_PROTOCOL_VERSION,
  type IuiDiagnostic,
  validateAndNegotiateSpec,
} from "./compiler.ts";

test("rejects unsafe JS globals and prototype pollution in expressions", () => {
  for (const bad of [
    "eval('1+1')",
    "Function('return 1')()",
    "window.location",
    "document.cookie",
    "process.env.HOME",
    "a.__proto__.polluted",
    "obj.constructor.prototype",
    "fetch('https://evil.example')",
  ]) {
    const res = analyzeExpression(bad);
    assert.equal(res.valid, false, `Expected unsafe expression rejected: ${bad}`);
  }
});

test("accepts pure arithmetic, comparison, ternary, and math expressions", () => {
  const res = analyzeExpression("round((price * qty * (1 - discount)) > 100 ? 10 : 0, 2)");
  assert.equal(res.valid, true);
  assert.deepEqual(res.deps.sort(), ["discount", "price", "qty"]);
});

test("detects cycles in derived reactive variables", () => {
  const diags: IuiDiagnostic[] = [];
  const order = detectDerivedCycles(
    {
      a: "b + 1",
      b: "c * 2",
      c: "a - 3",
      ok: "qty * 10",
    },
    diags,
  );
  assert.ok(diags.some((d) => d.code === "cyclic_derived"));
  assert.ok(order.includes("ok"));
});

test("streaming prefix compiler keeps completed blocks and omits broken tail", () => {
  const full = JSON.stringify({
    kind: "answer",
    schemaVersion: 2,
    blocks: [
      { kind: "text", text: 'quote with } and ] inside string' },
      { kind: "range", id: "n", label: "Count", min: 1, max: 10, value: 3 },
      { kind: "result", label: "Total", expr: "n * 75", unit: "g" },
    ],
  });
  const cut = full.indexOf('"Total"');
  const partial = compileStreamingAnswerPrefix(full.slice(0, cut));
  assert.ok(partial !== null);
  assert.equal((partial.blocks as unknown[]).length, 2);
});

test("compileIuiResponse compiles mixed markdown + UI, never leaks half JSON", () => {
  const raw = [
    "Intro paragraph.",
    "```intelligence-ui",
    '{"kind":"answer","schemaVersion":2,"blocks":[{"kind":"text","text":"First"},{"kind":"result","label":"Sum","expr":"1+2"}]}',
    "```",
    "Outro paragraph.",
    "```intelligence-ui",
    '{"kind":"answer","blocks":[{"kind":"text","text":"partial',
  ].join("\n");
  const compiled = compileIuiResponse(raw, { isStreaming: true });
  assert.equal(compiled.protocolVersion, IUI_PROTOCOL_VERSION);
  assert.equal(compiled.segments.some((s) => s.type === "streaming"), true);
  assert.equal(
    compiled.segments.some((s) => s.type === "markdown" && s.text.includes('"partial')),
    false,
  );
  assert.ok(compiled.stats.uiBlocks >= 1);
});

test("capability negotiation downgrades unsupported 3D/timer/animation specs", () => {
  const res = validateAndNegotiateSpec(
    { kind: "surface-3d", title: "Wave", expr: "sin(x)*cos(y)" },
    { supports3dCanvas: false, supportsAnimation: false, supportsTimers: false },
  );
  assert.equal(res.spec.kind, "function");
  assert.ok(res.diagnostics.some((d) => d.code === "capability_downgrade"));

  const html = validateAndNegotiateSpec(
    { kind: "html", title: "Demo", html: "<div>ok</div>", fallback: "Fallback text" },
    { supportsHtmlSandbox: false },
  );
  assert.equal(html.spec.kind, "text");
  assert.equal(html.spec.text, "Fallback text");
});

test("rejects oversized block arrays cleanly", () => {
  const blocks = Array.from({ length: 80 }, (_, i) => ({
    kind: "text",
    text: `b${i}`,
  }));
  const res = validateAndNegotiateSpec({ kind: "answer", blocks });
  assert.equal((res.spec.blocks as unknown[]).length, 64);
  assert.ok(res.diagnostics.some((d) => d.code === "block_limit"));
});
