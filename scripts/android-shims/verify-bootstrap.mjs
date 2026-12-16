#!/usr/bin/env node
/**
 * verify-bootstrap.mjs — behavioural check for android-bootstrap.mjs.
 *
 *   OMB_ANDROID_DNS_SERVERS=" 1.1.1.1 , 8.8.8.8 " OMB_SIMULATE_NO_LINK=1 \
 *     node verify-bootstrap.mjs <path/to/android-bootstrap.mjs>
 *
 * Asserts:
 *   - `fs.linkSync`, `fs.link` (callback) and `fs.promises.link` all succeed by
 *     copying when the kernel refuses hardlinks (OMB_SIMULATE_NO_LINK=1), and
 *     the ESM named exports see the patched functions;
 *   - an existing destination still fails with EEXIST (COPYFILE_EXCL);
 *   - OMB_ANDROID_DNS_SERVERS is parsed and applied via dns.setServers;
 *   - a second import is a no-op (safe when NODE_OPTIONS loads it everywhere).
 *
 * Prints one `bootstrap: ...` line per check and exits 1 on the first failure.
 */

import fs from "node:fs";
import fsp from "node:fs/promises";
import dns from "node:dns";
import module from "node:module";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";

const bootstrapPath = process.argv[2];
if (!bootstrapPath) {
  console.error("usage: verify-bootstrap.mjs <path/to/android-bootstrap.mjs>");
  process.exit(2);
}

const failures = [];
function check(name, condition, detail = "") {
  if (condition) {
    console.log(`bootstrap: ok   ${name}`);
  } else {
    console.log(`bootstrap: FAIL ${name}${detail ? ` (${detail})` : ""}`);
    failures.push(name);
  }
}

const work = await fsp.mkdtemp(path.join(os.tmpdir(), "omb-bootstrap-"));
const source = path.join(work, "source.txt");
await fsp.writeFile(source, "openmausbot\n");

const state = await import(pathToFileURL(bootstrapPath).href);
check("module exports a bootstrap state", Boolean(state.bootstrap), JSON.stringify(state.bootstrap?.links));
check("hardlink patch installed", state.bootstrap?.links === true);
check("fs.linkSync is patched", fs.linkSync.name !== "linkSync", fs.linkSync.name);
check("fs.promises.link is patched", fsp.link.name !== "link", fsp.link.name);

const esm = await import("node:fs");
check("ESM named export linkSync is patched", esm.linkSync.name !== "linkSync", esm.linkSync.name);
const esmPromises = await import("node:fs/promises");
check("ESM named export promises.link is patched", esmPromises.link.name !== "link", esmPromises.link.name);
check("syncBuiltinESMExports is available", typeof module.syncBuiltinESMExports === "function");

// 1. sync
const copyA = path.join(work, "copy-a.txt");
let syncOk = false;
try {
  fs.linkSync(source, copyA);
  syncOk = fs.readFileSync(copyA, "utf8") === "openmausbot\n";
} catch (error) {
  syncOk = false;
  console.log(`       linkSync error: ${error.code ?? error.message}`);
}
check("linkSync falls back to an exclusive copy", syncOk);

// 2. callback
const copyB = path.join(work, "copy-b.txt");
const callbackOk = await new Promise((resolve) => {
  fs.link(source, copyB, (error) => resolve(!error && fs.existsSync(copyB)));
});
check("link(src, dst, cb) keeps callback semantics", callbackOk);

// 3. promise
const copyC = path.join(work, "copy-c.txt");
let promiseOk = false;
try {
  await fsp.link(source, copyC);
  promiseOk = fs.existsSync(copyC);
} catch (error) {
  console.log(`       promises.link error: ${error.code ?? error.message}`);
}
check("promises.link falls back to an exclusive copy", promiseOk);

// 4. exclusive: an existing destination must still fail
let exclusiveCode = "";
try {
  fs.linkSync(source, copyA);
  exclusiveCode = "no-error";
} catch (error) {
  exclusiveCode = error.code;
}
check("existing destination still fails with EEXIST", exclusiveCode === "EEXIST", exclusiveCode);

// 5. DNS
const expected = ["1.1.1.1", "8.8.8.8"];
const actual = dns.getServers().map((entry) => entry.replace(/:\d+$/, ""));
check(
  "dns servers come from OMB_ANDROID_DNS_SERVERS",
  expected.every((server) => actual.includes(server)) && state.bootstrap?.dns?.source === "env",
  JSON.stringify({ actual, source: state.bootstrap?.dns?.source }),
);

// 6. idempotent
const again = await import(`${pathToFileURL(bootstrapPath).href}?again=1`);
check("second import reuses the installed state", again.bootstrap === state.bootstrap);

await fsp.rm(work, { recursive: true, force: true });

if (failures.length > 0) {
  console.error(`bootstrap: ${failures.length} check(s) failed: ${failures.join(", ")}`);
  process.exit(1);
}
console.log("bootstrap: all checks passed");
