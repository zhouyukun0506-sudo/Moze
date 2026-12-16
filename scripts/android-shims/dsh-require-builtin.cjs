"use strict";
/**
 * OpenMausBot Android fallback for `node-addon-require-builtin`.
 *
 * Upstream this package loads a Node-API addon (`require_builtin.node`) that
 * can reach Node's internal modules without `--expose-internals`. Android has
 * no prebuilt for `linux-arm64` bionic and the addon cannot be cross-compiled
 * for it here, so the harness prelude (`entry.mjs`) re-executes the runtime
 * with `--expose-internals` and this shim simply delegates to the ordinary
 * CommonJS loader, which is exactly what upstream itself tries first:
 *
 *     if (process.execArgv.includes("--expose-internals")) require(id)
 *
 * The surface is intentionally identical to the native module:
 *   requireBuiltin(id) -> the internal module (or a throw)
 *   isAllowedInternalId(id) -> boolean
 *   getBindingInfo() -> a description of this JavaScript binding
 *
 * Nothing is cached or kept alive, so a child process that inherits this
 * package (via NODE_OPTIONS) behaves like a normal Node process.
 */

const INTERNAL_PREFIX = "internal/";

function requireBuiltin(moduleId) {
  if (!isAllowedInternalId(moduleId)) {
    const error = new Error(`require-builtin: '${String(moduleId)}' is not an internal module id`);
    error.code = "ERR_REQUIRE_BUILTIN_DENIED";
    throw error;
  }
  try {
    // eslint-disable-next-line no-undef -- CommonJS module scope
    return require(moduleId);
  } catch (error) {
    const wrapped = new Error(
      `require-builtin: cannot load '${moduleId}' (start the runtime with --expose-internals): ${
        error && error.message ? error.message : String(error)
      }`,
    );
    wrapped.code = "ERR_REQUIRE_BUILTIN_UNAVAILABLE";
    wrapped.cause = error;
    throw wrapped;
  }
}

function isAllowedInternalId(moduleId) {
  return typeof moduleId === "string" && moduleId.startsWith(INTERNAL_PREFIX);
}

function getBindingInfo() {
  return Object.freeze({
    mode: "javascript",
    product: "require-builtin",
    backend: "napi",
    abi: "napi-v9",
    bindingPath: __filename,
    bindingSource: "openmausbot-android-fallback",
  });
}

const api = { requireBuiltin, isAllowedInternalId, getBindingInfo };
module.exports = api;
module.exports.default = api;
