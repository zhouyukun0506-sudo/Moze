import { execFileSync } from "node:child_process";
import { X509Certificate } from "node:crypto";
import { chmodSync, existsSync, mkdirSync, readFileSync, renameSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";

export interface CompanionTlsMaterial {
  key: string;
  cert: string;
  /** 64-character lowercase SHA-256 hex digest of the DER leaf certificate. */
  fingerprint: string;
  /** True when the certificate differs from the last recorded identity until acknowledged. */
  changed?: boolean;
  /** The identity paired phones still have pinned, when it changed. */
  previousFingerprint?: string;
}

interface TlsIdentityRecord {
  fingerprint: string;
  pendingChange?: { from: string; at: number };
}

const KEY_FILE = "tls-key.pem";
const CERT_FILE = "tls-cert.pem";
const IDENTITY_FILE = "tls-identity.json";
const MIN_REMAINING_MS = 7 * 86_400_000;

function readIdentity(dir: string): TlsIdentityRecord | null {
  try {
    const raw = JSON.parse(readFileSync(join(dir, IDENTITY_FILE), "utf8")) as Partial<TlsIdentityRecord>;
    if (!raw || typeof raw.fingerprint !== "string" || !/^[0-9a-f]{64}$/.test(raw.fingerprint)) return null;
    const pending = raw.pendingChange;
    return {
      fingerprint: raw.fingerprint,
      ...(pending && typeof pending.from === "string" && /^[0-9a-f]{64}$/.test(pending.from) && typeof pending.at === "number"
        ? { pendingChange: { from: pending.from, at: pending.at } }
        : {}),
    };
  } catch {
    return null;
  }
}

function writeIdentity(dir: string, record: TlsIdentityRecord): void {
  const target = join(dir, IDENTITY_FILE);
  const temp = `${target}.${process.pid}.tmp`;
  writeFileSync(temp, JSON.stringify(record, null, 2), { mode: 0o600 });
  chmodSync(temp, 0o600);
  renameSync(temp, target);
}

/** Clears the identity-change warning after the owner verified the new certificate (or re-paired). */
export function acknowledgeCompanionTlsChange(dir: string): boolean {
  const stored = readIdentity(dir);
  if (!stored) return false;
  if (!stored.pendingChange) return true;
  writeIdentity(dir, { fingerprint: stored.fingerprint });
  return true;
}

/** Whether a certificate change is still waiting for verification/re-pairing. */
export function companionTlsIdentityChanged(dir: string): boolean {
  return Boolean(readIdentity(dir)?.pendingChange);
}

function readExisting(keyPath: string, certPath: string): CompanionTlsMaterial | null {
  if (!existsSync(keyPath) || !existsSync(certPath)) return null;
  try {
    const key = readFileSync(keyPath, "utf8");
    const cert = readFileSync(certPath, "utf8");
    if (!key.includes("PRIVATE KEY") || !cert.includes("BEGIN CERTIFICATE")) return null;
    const x509 = new X509Certificate(cert);
    const validTo = Date.parse(x509.validTo);
    if (!Number.isFinite(validTo) || validTo - Date.now() < MIN_REMAINING_MS) return null;
    const fingerprint = x509.fingerprint256.replace(/:/g, "").toLowerCase();
    if (!/^[0-9a-f]{64}$/.test(fingerprint)) return null;
    return { key, cert, fingerprint };
  } catch {
    return null;
  }
}

/**
 * Ensures a persistent ECDSA P-256 self-signed TLS certificate exists in `dir`
 * and returns its PEM material along with the SHA-256 certificate fingerprint
 * pinned by mobile clients.
 */
export function ensureCompanionTls(dir: string): CompanionTlsMaterial {
  mkdirSync(dir, { recursive: true, mode: 0o700 });
  const keyPath = join(dir, KEY_FILE);
  const certPath = join(dir, CERT_FILE);
  const existing = readExisting(keyPath, certPath);
  let material = existing;
  if (!material) {
    rmSync(keyPath, { force: true });
    rmSync(certPath, { force: true });
    const openssl = existsSync("/usr/bin/openssl") ? "/usr/bin/openssl" : "openssl";
    execFileSync(openssl, ["ecparam", "-name", "prime256v1", "-genkey", "-noout", "-out", keyPath], {
      stdio: "ignore",
    });
    execFileSync(
      openssl,
      ["req", "-new", "-x509", "-key", keyPath, "-out", certPath, "-days", "825", "-subj", "/CN=Moze Companion"],
      { stdio: "ignore" },
    );
    chmodSync(keyPath, 0o600);
    chmodSync(certPath, 0o600);
    material = readExisting(keyPath, certPath);
    if (!material) throw new Error("Failed to generate Companion TLS certificate");
  }
  // A changed certificate invalidates everything phones pinned: remember the
  // old identity and keep a pending-change marker until the owner acknowledges
  // it (after verifying / re-pairing). First run records the current identity.
  const stored = readIdentity(dir);
  let pending = stored?.pendingChange;
  if (!stored) {
    writeIdentity(dir, { fingerprint: material.fingerprint });
  } else if (stored.fingerprint !== material.fingerprint) {
    // Keep the original identity phones still have pinned if it rotates again before acknowledgement.
    pending = { from: stored.pendingChange?.from ?? stored.fingerprint, at: Date.now() };
    writeIdentity(dir, { fingerprint: material.fingerprint, pendingChange: pending });
  }
  return {
    ...material,
    ...(pending ? { changed: true, previousFingerprint: pending.from } : { changed: false }),
  };
}
