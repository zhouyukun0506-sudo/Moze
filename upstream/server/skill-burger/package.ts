import { createHash, createHmac, timingSafeEqual } from "node:crypto";

import { workflowSchema, type Workflow } from "../../shared/skill-burger/format.ts";
import { redactSecretsInText } from "../../shared/redact.ts";

export const SKILL_BURGER_PACKAGE_FORMAT = "skill-burger-package";
export const SKILL_BURGER_PACKAGE_VERSION = 1;

export type SkillBurgerInputType = "text" | "number" | "boolean" | "json";

export interface SkillBurgerInputField {
  name: string;
  label: string;
  type: SkillBurgerInputType;
  required: boolean;
  default?: unknown;
}

export interface SkillBurgerPackage {
  format: typeof SKILL_BURGER_PACKAGE_FORMAT;
  version: typeof SKILL_BURGER_PACKAGE_VERSION;
  author: string;
  exportedAt: string;
  workflow: Workflow;
  inputs: SkillBurgerInputField[];
  sha256: string;
  signatureAlgorithm?: "hmac-sha256";
  signature?: string;
}

export type ImportSkillBurgerPackageResult =
  | { ok: true; workflow: Workflow; inputs: SkillBurgerInputField[]; formSchema: { fields: SkillBurgerInputField[] }; package: SkillBurgerPackage; sha256: string }
  | { ok: false; error: string };

const SECRET_KEY = /(?:^|_)(?:api[_-]?key|apikey|secret|token|password|passwd|pwd|auth|authorization|credential|credentials|private[_-]?key|access[_-]?key|secret[_-]?key|bearer|cookie|session[_-]?id|signing[_-]?key)(?:$|_)/i;
const SECRET_COMPACT_KEY = /^(?:apikey|secretkey|accesskey|privatekey|authkey|bearertoken|authtoken|accesstoken|refreshtoken|sessiontoken)$/i;

function isSecretKey(key: string): boolean {
  if (key.startsWith("$")) return false;
  return SECRET_KEY.test(key) || SECRET_COMPACT_KEY.test(key.toLowerCase());
}

function scrubString(value: string): string {
  const redacted = redactSecretsInText(value);
  return redacted.length > 0 ? redacted : "[redacted]";
}

function scrubValue(value: unknown, stats: { removedKeys: number; redactedStrings: number }): unknown {
  if (typeof value === "string") {
    const next = scrubString(value);
    if (next !== value) stats.redactedStrings += 1;
    return next;
  }
  if (Array.isArray(value)) return value.map((item) => scrubValue(item, stats));
  if (value && typeof value === "object") {
    const out: Record<string, unknown> = {};
    for (const [key, entry] of Object.entries(value as Record<string, unknown>)) {
      if (isSecretKey(key)) {
        stats.removedKeys += 1;
        continue;
      }
      out[key] = scrubValue(entry, stats);
    }
    return out;
  }
  return value;
}

function scrubWorkflowArgs(args: Workflow["args"], stats: { removedKeys: number; redactedStrings: number }): Workflow["args"] {
  const out: Workflow["args"] = {};
  for (const [name, spec] of Object.entries(args)) {
    if (isSecretKey(name)) {
      stats.removedKeys += 1;
      continue;
    }
    const next: { default?: unknown; label?: string } = {};
    if ("default" in spec) next.default = scrubValue(spec.default, stats);
    if (spec.label !== undefined) next.label = scrubString(spec.label);
    out[name] = next;
  }
  return out;
}

function inputTypeOf(value: unknown): SkillBurgerInputType {
  if (typeof value === "number") return "number";
  if (typeof value === "boolean") return "boolean";
  if (value !== null && typeof value === "object") return "json";
  return "text";
}

export function extractSkillBurgerInputs(workflow: Workflow): SkillBurgerInputField[] {
  return Object.entries(workflow.args).map(([name, spec]) => {
    const field: SkillBurgerInputField = {
      name,
      label: spec.label?.trim() ? spec.label : name,
      type: inputTypeOf(spec.default),
      required: spec.default === undefined,
    };
    if (spec.default !== undefined) field.default = spec.default;
    return field;
  });
}

function canonicalJson(value: unknown): string {
  if (value === undefined) return "null";
  if (value === null || typeof value !== "object") return JSON.stringify(value) ?? "null";
  if (Array.isArray(value)) return `[${value.map((item) => canonicalJson(item)).join(",")}]`;
  const record = value as Record<string, unknown>;
  const keys = Object.keys(record).filter((key) => record[key] !== undefined).sort();
  return `{${keys.map((key) => `${JSON.stringify(key)}:${canonicalJson(record[key])}`).join(",")}}`;
}

function hashPayload(payload: Omit<SkillBurgerPackage, "sha256" | "signature" | "signatureAlgorithm">): string {
  return createHash("sha256").update(canonicalJson(payload), "utf8").digest("hex");
}

function hmacHex(keyHex: string, message: string): string | null {
  if (!/^(?:[0-9a-fA-F]{2})+$/.test(keyHex)) return null;
  return createHmac("sha256", Buffer.from(keyHex, "hex")).update(message, "utf8").digest("hex");
}

function safeHexEqual(a: string, b: string): boolean {
  if (!/^[0-9a-fA-F]+$/.test(a) || !/^[0-9a-fA-F]+$/.test(b)) return false;
  const bufA = Buffer.from(a, "hex");
  const bufB = Buffer.from(b, "hex");
  if (bufA.length === 0 || bufA.length !== bufB.length) return false;
  return timingSafeEqual(bufA, bufB);
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}

export function exportSkillBurgerPackage(input: {
  workflow: unknown;
  author: string;
  signingKeyHex?: string;
  exportedAt?: string;
}): SkillBurgerPackage {
  const normalized = workflowSchema.parse(input.workflow);
  const author = input.author.trim();
  if (!author) throw new Error("author is required");

  const stats = { removedKeys: 0, redactedStrings: 0 };
  const scrubbedArgs = scrubWorkflowArgs(normalized.args, stats);
  const scrubbedSteps = normalized.steps.map((step) => scrubValue(step, stats));
  const cleanSummary = scrubString(normalized.summary);
  const cleanWorkflow = workflowSchema.parse({ ...normalized, summary: cleanSummary, args: scrubbedArgs, steps: scrubbedSteps });
  const inputs = extractSkillBurgerInputs(cleanWorkflow);

  const unsigned: Omit<SkillBurgerPackage, "sha256" | "signature" | "signatureAlgorithm"> = {
    format: SKILL_BURGER_PACKAGE_FORMAT,
    version: SKILL_BURGER_PACKAGE_VERSION,
    author: scrubString(author),
    exportedAt: input.exportedAt ?? new Date().toISOString(),
    workflow: cleanWorkflow,
    inputs,
  };
  const sha256 = hashPayload(unsigned);
  const pkg: SkillBurgerPackage = { ...unsigned, sha256 };

  if (input.signingKeyHex !== undefined) {
    const signature = hmacHex(input.signingKeyHex, sha256);
    if (!signature) throw new Error("signingKeyHex must be non-empty hex with an even number of characters");
    pkg.signatureAlgorithm = "hmac-sha256";
    pkg.signature = signature;
  }
  return pkg;
}

export function serializeSkillBurgerPackage(pkg: SkillBurgerPackage): string {
  return JSON.stringify(pkg, null, 2);
}

function validInputs(value: unknown): value is SkillBurgerInputField[] {
  if (!Array.isArray(value)) return false;
  return value.every((entry) =>
    isRecord(entry) &&
    typeof entry.name === "string" &&
    entry.name.length > 0 &&
    typeof entry.label === "string" &&
    (entry.type === "text" || entry.type === "number" || entry.type === "boolean" || entry.type === "json") &&
    typeof entry.required === "boolean");
}

export function importSkillBurgerPackage(
  rawJson: string | unknown,
  options: { verifyKeyHex?: string } = {},
): ImportSkillBurgerPackageResult {
  let decoded: unknown = rawJson;
  if (typeof rawJson === "string") {
    try {
      decoded = JSON.parse(rawJson);
    } catch {
      return { ok: false, error: "package is not valid JSON" };
    }
  }
  if (!isRecord(decoded)) return { ok: false, error: "package must be a JSON object" };

  if (decoded.format !== SKILL_BURGER_PACKAGE_FORMAT) return { ok: false, error: "unrecognized Skill Burger package format" };
  if (decoded.version !== SKILL_BURGER_PACKAGE_VERSION) return { ok: false, error: "unsupported Skill Burger package version" };
  if (typeof decoded.author !== "string" || !decoded.author.trim()) return { ok: false, error: "package author is missing" };
  if (typeof decoded.exportedAt !== "string" || !decoded.exportedAt) return { ok: false, error: "package exportedAt is missing" };
  if (typeof decoded.sha256 !== "string" || !/^[0-9a-f]{64}$/i.test(decoded.sha256)) {
    return { ok: false, error: "package sha256 digest is missing or malformed" };
  }
  if (!validInputs(decoded.inputs)) return { ok: false, error: "package inputs schema is invalid" };

  const { sha256, signature, signatureAlgorithm, ...rest } = decoded;
  const computed = hashPayload(rest as Omit<SkillBurgerPackage, "sha256" | "signature" | "signatureAlgorithm">);
  if (!safeHexEqual(computed, sha256)) return { ok: false, error: "package content hash mismatch (payload was modified)" };

  if (signature !== undefined) {
    if (typeof signature !== "string" || !signature) return { ok: false, error: "package signature is malformed" };
    if (signatureAlgorithm !== undefined && signatureAlgorithm !== "hmac-sha256") {
      return { ok: false, error: "unsupported signature algorithm" };
    }
    if (!options.verifyKeyHex) return { ok: false, error: "verification key is required for a signed package" };
    const expected = hmacHex(options.verifyKeyHex, sha256);
    if (!expected) return { ok: false, error: "verification key must be non-empty hex" };
    if (!safeHexEqual(expected, signature)) return { ok: false, error: "invalid HMAC-SHA256 package signature" };
  } else if (options.verifyKeyHex !== undefined) {
    return { ok: false, error: "expected a signed package, but signature is missing" };
  }

  const parsedWorkflow = workflowSchema.safeParse(decoded.workflow);
  if (!parsedWorkflow.success) return { ok: false, error: `invalid workflow in package: ${parsedWorkflow.error.issues[0]?.message ?? "schema error"}` };

  const pkg: SkillBurgerPackage = {
    ...(rest as Omit<SkillBurgerPackage, "sha256" | "signature" | "signatureAlgorithm">),
    sha256,
    ...(signature !== undefined ? { signature: signature as string, signatureAlgorithm: "hmac-sha256" as const } : {}),
  };
  return {
    ok: true,
    workflow: parsedWorkflow.data,
    inputs: decoded.inputs,
    formSchema: { fields: decoded.inputs },
    package: pkg,
    sha256,
  };
}
