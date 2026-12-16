import { execFileSync } from "node:child_process";
import { X509Certificate } from "node:crypto";
import { chmodSync, existsSync, mkdirSync, readFileSync, rmSync } from "node:fs";
import { join } from "node:path";

export interface CompanionTlsMaterial {
  key: string;
  cert: string;
  /** 64-character lowercase SHA-256 hex digest of the DER leaf certificate. */
  fingerprint: string;
}

const KEY_FILE = "tls-key.pem";
const CERT_FILE = "tls-cert.pem";
const MIN_REMAINING_MS = 7 * 86_400_000;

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
  if (existing) return existing;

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
  const created = readExisting(keyPath, certPath);
  if (!created) throw new Error("Failed to generate Companion TLS certificate");
  return created;
}
