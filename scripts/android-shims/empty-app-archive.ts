#!/usr/bin/env bun
/**
 * empty-app-archive.ts — write an OpenCode web-UI archive with no entries.
 *
 * `build-node.ts` normally builds `packages/app` (the browser UI) into a
 * brotli-compressed archive that the Node bundle serves over HTTP. The Android
 * APK never opens that UI (OpenMausBot renders its own WebView and drives
 * OpenCode over ACP stdio), so `OMB_SKIP_OPENCODE_APP=1` swaps in this empty
 * archive to keep the bundle small and the build fast.
 *
 *   bun empty-app-archive.ts <output-path>
 *
 * Reads the archive format straight from the OpenCode checkout:
 *   <repo>/sources/opencode/packages/cli/src/app-archive.ts
 */

import { mkdir } from "node:fs/promises"
import { dirname, resolve } from "node:path"
import { fileURLToPath } from "node:url"

const output = process.argv[2]
if (!output) {
  console.error("usage: empty-app-archive.ts <output-path>")
  process.exit(2)
}

const moduleUrl = new URL("../../sources/opencode/packages/cli/src/app-archive.ts", import.meta.url)
if (!(await Bun.file(fileURLToPath(moduleUrl)).exists())) {
  console.error(`empty-app-archive: cannot find ${moduleUrl.pathname}`)
  process.exit(2)
}

const { AppArchive } = await import(moduleUrl.href)
const path = resolve(output)
await mkdir(dirname(path), { recursive: true })
await Bun.write(path, AppArchive.encode([]))
console.error(`empty opencode app archive: ${path}`)
