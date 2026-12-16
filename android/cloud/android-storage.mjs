/**
 * AES-256-GCM stand-in for Electron's `safeStorage` on Android.
 *
 * The desktop app encrypts the MausBot Cloud sign-in record with Chromium `safeStorage`
 * (Keychain/DPAPI/libsecret) before writing `cloud-account.bin`; `managed-desktop.mjs`
 * receives that as an injected `{ available, encrypt, decrypt }` object. Android has no
 * OS keychain API exposed to the bundled Node server, so this module is the injected
 * encryption for it: the same `cloud-account.bin` records, encrypted with a random
 * 256-bit key kept in a separate file under the app's private data directory.
 *
 * Record format (one self-contained binary blob, versioned by its magic):
 *
 *     offset  size  field
 *          0     5  magic "OMBC1" (ASCII)
 *          5    12  AES-GCM nonce (random per write)
 *         17    16  AES-GCM authentication tag
 *         33     n  ciphertext: UTF-8 JSON of the sign-in record
 *
 * Key file: 32 raw random bytes, created with mode 0600 (directory 0700) on first write.
 * The key never leaves the app-private data directory and is never part of config.json,
 * backups or the WebView. Losing it only makes the record unreadable, which the store
 * treats like an OS keychain that can no longer decrypt it (the person signs in again).
 */
import { createCipheriv, createDecipheriv, randomBytes } from "node:crypto";
import { constants } from "node:fs";
import fs from "node:fs/promises";
import path from "node:path";

/** ASCII prefix of every encrypted record this module writes. */
export const CLOUD_RECORD_MAGIC = "OMBC1";
export const CLOUD_KEY_BYTES = 32;
const MAGIC = Buffer.from(CLOUD_RECORD_MAGIC, "ascii");
const IV_BYTES = 12;
const TAG_BYTES = 16;
const HEADER_BYTES = MAGIC.length + IV_BYTES + TAG_BYTES;

const invalidKey = () => Object.assign(new Error("The saved MausBot Cloud storage key is invalid."), { code: "cloud_key_invalid" });
const invalidRecord = () => Object.assign(new Error("This MausBot Cloud record could not be decrypted."), { code: "cloud_record_unreadable" });

/** Reads an existing key file without following symlinks, and tightens a widened mode back to 0600. */
async function readKeyFile(file) {
  const handle = await fs.open(file, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    const stat = await handle.stat();
    if (!stat.isFile() || stat.size !== CLOUD_KEY_BYTES) throw invalidKey();
    if ((stat.mode & 0o077) !== 0) await fs.chmod(file, 0o600).catch(() => {});
    const bytes = await handle.readFile();
    return bytes.length === CLOUD_KEY_BYTES ? bytes : (() => { throw invalidKey(); })();
  } finally {
    await handle.close();
  }
}

/**
 * The injected `encryption` for `createManagedDesktopStore({ file, encryption })`.
 *
 * `available()` makes sure a usable key exists (an Android app-private directory can always
 * make one); `encrypt(text)` returns the Buffer written to the `.bin` record, and
 * `decrypt(bytes)` returns the UTF-8 text. Both are async, as the desktop's safeStorage is.
 */
export function createAndroidCloudEncryption({ keyFile, warn = (message) => console.warn(message) } = {}) {
  if (typeof keyFile !== "string" || !keyFile.trim()) throw new Error("A key file is required for the MausBot Cloud storage.");
  let key = null;
  async function material() {
    if (key) return key;
    await fs.mkdir(path.dirname(keyFile), { recursive: true, mode: 0o700 });
    try {
      key = await readKeyFile(keyFile);
    } catch (error) {
      if (error?.code !== "ENOENT") throw error;
      const created = randomBytes(CLOUD_KEY_BYTES);
      try {
        const handle = await fs.open(keyFile, "wx", 0o600);
        try {
          await handle.writeFile(created);
          await handle.sync();
        } finally {
          await handle.close();
        }
        key = created;
      } catch (createError) {
        // Another request (or a previous run) created the key between the read and the create.
        if (createError?.code !== "EEXIST") throw createError;
        key = await readKeyFile(keyFile);
      }
    }
    if (!Buffer.isBuffer(key) || key.length !== CLOUD_KEY_BYTES) throw invalidKey();
    return key;
  }
  return {
    /** The key file's path, for diagnostics only: never serve it or log its contents. */
    keyFile,
    async available() {
      await material();
      return true;
    },
    async encrypt(text) {
      if (typeof text !== "string") throw new TypeError("Only text can be encrypted for the MausBot Cloud record.");
      const secret = await material();
      const iv = randomBytes(IV_BYTES);
      try {
        const cipher = createCipheriv("aes-256-gcm", secret, iv);
        cipher.setAAD(MAGIC);
        const body = Buffer.concat([cipher.update(text, "utf8"), cipher.final()]);
        return Buffer.concat([MAGIC, iv, cipher.getAuthTag(), body]);
      } catch (error) {
        warn(`[cloud] sign-in record could not be encrypted: ${error?.message ?? error}`);
        throw error;
      }
    },
    async decrypt(record) {
      const secret = await material();
      const bytes = Buffer.isBuffer(record) ? record : Buffer.from(record ?? []);
      if (bytes.length <= HEADER_BYTES || !bytes.subarray(0, MAGIC.length).equals(MAGIC)) throw invalidRecord();
      const iv = bytes.subarray(MAGIC.length, MAGIC.length + IV_BYTES);
      const tag = bytes.subarray(MAGIC.length + IV_BYTES, HEADER_BYTES);
      try {
        const decipher = createDecipheriv("aes-256-gcm", secret, iv);
        decipher.setAAD(MAGIC);
        decipher.setAuthTag(tag);
        return Buffer.concat([decipher.update(bytes.subarray(HEADER_BYTES)), decipher.final()]).toString("utf8");
      } catch {
        throw invalidRecord();
      }
    },
  };
}
