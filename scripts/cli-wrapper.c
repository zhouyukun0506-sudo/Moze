/*
 * cli-wrapper.c — tiny Android PIE launcher for the OpenMausBot JS harnesses.
 *
 * Android (targetSdk 35 + SELinux W^X) refuses to exec binaries that live in
 * the app data directory, but is happy to exec ELF files that PackageManager
 * extracted into nativeLibraryDir.  This wrapper is shipped as
 * `libdsh_cli.so` / `libopencode_cli.so` and simply re-execs the Node.js
 * runtime (`libnode.so`) with the matching JS entry point.
 *
 *   execv("<native_lib_dir>/libnode.so",
 *         ["<native_lib_dir>/libnode.so", <OMB_NODE_FLAGS>, "<entry>.mjs", ...argv[1..]])
 *
 * Build (see scripts/build-node-android.sh):
 *
 *   $NDK/bin/aarch64-linux-android26-clang -O2 -fPIE -pie \
 *       -Wl,-z,max-page-size=16384 \
 *       -DOMB_WRAPPER_NAME='"dsh"' \
 *       -DOMB_ENTRY_ENV='"OMB_DSH_ENTRY"' \
 *       -DOMB_ENTRY_REL='"harnesses/dsh/entry.mjs"' \
 *       -DOMB_NODE_FLAGS='"--expose-internals"' \
 *       scripts/cli-wrapper.c -o staged/jniLibs/arm64-v8a/libdsh_cli.so
 *
 * Environment:
 *   OMB_NATIVE_LIB_DIR   the directory holding libnode.so itself, not its
 *                        parent (optional; otherwise /proc/self/exe's
 *                        directory, argv[0]'s directory or its parent are
 *                        probed)
 *   OMB_APP_DIR          app files dir (used for the default entry location)
 *   OMB_<NAME>_ENTRY     explicit path to the JS entry (see OMB_ENTRY_ENV)
 *
 * Node flags compiled in as OMB_NODE_FLAGS are passed to the runtime before the
 * entry point. The harness entries need them from the very first process
 * (`--expose-internals` for dsh, `--use-system-ca` for opencode); without them
 * each entry re-execs Node a second time, which doubles a cold start on a
 * phone — enough to miss the server's 8 s `--version` probe on slow storage.
 * Passing them here keeps the flag scoped to this harness process (it is not
 * exported through NODE_OPTIONS, so grandchildren stay untouched).
 */

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

#ifndef OMB_WRAPPER_NAME
#define OMB_WRAPPER_NAME "cli"
#endif

#ifndef OMB_ENTRY_ENV
#define OMB_ENTRY_ENV "OMB_CLI_ENTRY"
#endif

#ifndef OMB_ENTRY_REL
#define OMB_ENTRY_REL "harnesses/cli/entry.mjs"
#endif

#ifndef OMB_NODE_FLAGS
#define OMB_NODE_FLAGS ""
#endif

#define OMB_NODE_LIB "libnode.so"

static void die(const char *fmt, const char *a, const char *b) {
  fprintf(stderr, "%s: ", OMB_WRAPPER_NAME);
  fprintf(stderr, fmt, a ? a : "", b ? b : "");
  fputc('\n', stderr);
  exit(127);
}

/* Copy `path` into `out` and cut it down to its directory component. */
static int dir_of(const char *path, char *out, size_t out_size) {
  size_t len;
  if (path == NULL || path[0] == '\0') {
    return -1;
  }
  len = strlen(path);
  if (len + 1 > out_size) {
    return -1;
  }
  memcpy(out, path, len + 1);
  while (len > 1 && out[len - 1] == '/') {
    out[--len] = '\0';
  }
  while (len > 0 && out[len - 1] != '/') {
    out[--len] = '\0';
  }
  while (len > 0 && out[len - 1] == '/') {
    out[--len] = '\0';
  }
  if (len == 0) {
    strcpy(out, ".");
  }
  return 0;
}

/* `<a>/<b>` into out; `b` may be absolute-ish, no traversal is resolved. */
static int path_join(const char *a, const char *b, char *out, size_t out_size) {
  int n;
  if (a == NULL || b == NULL) {
    return -1;
  }
  n = snprintf(out, out_size, "%s/%s", a, b);
  if (n < 0 || (size_t)n >= out_size) {
    return -1;
  }
  return 0;
}

static int is_executable(const char *path) {
  return path != NULL && path[0] != '\0' && access(path, X_OK) == 0;
}

static int is_readable(const char *path) {
  return path != NULL && path[0] != '\0' && access(path, R_OK) == 0;
}

/* Copy a directory path verbatim, dropping trailing slashes. */
static int trim_dir(const char *dir, char *out, size_t out_size) {
  size_t len;
  if (dir == NULL || dir[0] == '\0') {
    return -1;
  }
  len = strlen(dir);
  if (len + 1 > out_size) {
    return -1;
  }
  memcpy(out, dir, len + 1);
  while (len > 1 && out[len - 1] == '/') {
    out[--len] = '\0';
  }
  return 0;
}

/*
 * Resolve the directory that holds libnode.so.  Order:
 *   1. $OMB_NATIVE_LIB_DIR
 *   2. directory of /proc/self/exe (works even when argv[0] is a symlink
 *      from filesDir/bin -> nativeLibraryDir/lib*.so)
 *   3. directory of argv[0]
 *   4. parent of argv[0]'s directory (e.g. <filesDir>/bin/..)
 */
static int resolve_lib_dir(const char *argv0, char *out, size_t out_size) {
  const char *env = getenv("OMB_NATIVE_LIB_DIR");
  char candidate[PATH_MAX];
  char node_path[PATH_MAX];
  char link_target[PATH_MAX];
  ssize_t n;

  if (env != NULL && env[0] != '\0') {
    char direct[PATH_MAX];
    /* The variable names the directory that holds libnode.so. Treating it as
     * a file path here (dir_of) cut off its last component, so every caller
     * that set OMB_NATIVE_LIB_DIR — the app's own environment — looked one
     * level too high and reported "node runtime not executable". Accept the
     * directory itself, and a file inside it for old callers. */
    if (trim_dir(env, direct, sizeof(direct)) == 0) {
      if (path_join(direct, OMB_NODE_LIB, node_path, sizeof(node_path)) == 0 &&
          is_executable(node_path)) {
        strncpy(out, direct, out_size - 1);
        out[out_size - 1] = '\0';
        return 0;
      }
      if (dir_of(direct, candidate, sizeof(candidate)) == 0 &&
          path_join(candidate, OMB_NODE_LIB, node_path, sizeof(node_path)) == 0 &&
          is_executable(node_path)) {
        strncpy(out, candidate, out_size - 1);
        out[out_size - 1] = '\0';
        return 0;
      }
      /* Configured but unusable: keep the configured directory so the caller
       * sees a precise error instead of a silently guessed one. */
      strncpy(out, direct, out_size - 1);
      out[out_size - 1] = '\0';
      return 0;
    }
  }

  n = readlink("/proc/self/exe", link_target, sizeof(link_target) - 1);
  if (n > 0) {
    link_target[n] = '\0';
    if (dir_of(link_target, candidate, sizeof(candidate)) == 0 &&
        path_join(candidate, OMB_NODE_LIB, node_path, sizeof(node_path)) == 0 &&
        is_executable(node_path)) {
      strncpy(out, candidate, out_size - 1);
      out[out_size - 1] = '\0';
      return 0;
    }
  }

  if (argv0 != NULL && strchr(argv0, '/') != NULL &&
      dir_of(argv0, candidate, sizeof(candidate)) == 0) {
    if (path_join(candidate, OMB_NODE_LIB, node_path, sizeof(node_path)) == 0 &&
        is_executable(node_path)) {
      strncpy(out, candidate, out_size - 1);
      out[out_size - 1] = '\0';
      return 0;
    }
    /* filesDir/bin/dsh -> filesDir/bin -> filesDir */
    {
      char parent[PATH_MAX];
      if (dir_of(candidate, parent, sizeof(parent)) == 0 &&
          path_join(parent, OMB_NODE_LIB, node_path, sizeof(node_path)) == 0 &&
          is_executable(node_path)) {
        strncpy(out, parent, out_size - 1);
        out[out_size - 1] = '\0';
        return 0;
      }
    }
    strncpy(out, candidate, out_size - 1);
    out[out_size - 1] = '\0';
    return 0;
  }

  return -1;
}

/*
 * Resolve the JS entry point.  Order:
 *   1. $OMB_<NAME>_ENTRY
 *   2. $OMB_APP_DIR/<entry_rel>
 *   3. <lib_dir>/../<entry_rel>   (filesDir/bin -> filesDir)
 *   4. <lib_dir>/<entry_rel>
 */
static int take_path(const char *path, char *out, size_t out_size) {
  if (path == NULL || path[0] == '\0' || strlen(path) + 1 > out_size) {
    return -1;
  }
  memcpy(out, path, strlen(path) + 1);
  return 0;
}

static int resolve_entry(const char *lib_dir, char *out, size_t out_size) {
  const char *env = getenv(OMB_ENTRY_ENV);
  const char *app_dir = getenv("OMB_APP_DIR");
  char candidate[PATH_MAX];
  char parent[PATH_MAX];

  /* An explicit override is authoritative (even if it does not exist yet:
   * the caller then gets a precise "entry not readable" error). */
  if (env != NULL && env[0] != '\0') {
    return take_path(env, out, out_size);
  }

  if (app_dir != NULL && app_dir[0] != '\0' &&
      path_join(app_dir, OMB_ENTRY_REL, candidate, sizeof(candidate)) == 0 &&
      is_readable(candidate)) {
    return take_path(candidate, out, out_size);
  }

  if (dir_of(lib_dir, parent, sizeof(parent)) == 0 &&
      path_join(parent, OMB_ENTRY_REL, candidate, sizeof(candidate)) == 0 &&
      is_readable(candidate)) {
    return take_path(candidate, out, out_size);
  }

  if (path_join(lib_dir, OMB_ENTRY_REL, candidate, sizeof(candidate)) == 0) {
    return take_path(candidate, out, out_size);
  }

  return -1;
}

int main(int argc, char **argv) {
  char lib_dir[PATH_MAX];
  char node_path[PATH_MAX];
  char entry[PATH_MAX];
  char **child_argv;
  const char *argv0;
  int i;
  int out_index;

  argv0 = (argc > 0 && argv[0] != NULL) ? argv[0] : OMB_WRAPPER_NAME;

  if (resolve_lib_dir(argv0, lib_dir, sizeof(lib_dir)) != 0) {
    die("cannot locate %s (set OMB_NATIVE_LIB_DIR)", OMB_NODE_LIB, NULL);
  }
  if (path_join(lib_dir, OMB_NODE_LIB, node_path, sizeof(node_path)) != 0) {
    die("path too long: %s/%s", lib_dir, OMB_NODE_LIB);
  }
  if (resolve_entry(lib_dir, entry, sizeof(entry)) != 0) {
    die("cannot resolve JS entry (%s, OMB_APP_DIR, %s)", OMB_ENTRY_ENV, OMB_ENTRY_REL);
  }

  if (!is_executable(node_path)) {
    die("node runtime not executable: %s (errno=%s)", node_path,
        strerror(errno));
  }
  if (!is_readable(entry)) {
    die("JS entry not readable: %s (hint: set %s)", entry, OMB_ENTRY_ENV);
  }

  /* node_path, [node flags...], entry, argv[1..], NULL */
  {
    size_t flag_count = 0;
    char *flag_copy = NULL;
    char *cursor;
    if (OMB_NODE_FLAGS[0] != '\0') {
      flag_copy = strdup(OMB_NODE_FLAGS);
      if (flag_copy == NULL) {
        die("out of memory", NULL, NULL);
      }
      for (cursor = strtok(flag_copy, " "); cursor != NULL; cursor = strtok(NULL, " ")) {
        flag_count++;
      }
      /* strtok consumed the string: take a fresh copy for execv. */
      free(flag_copy);
      flag_copy = strdup(OMB_NODE_FLAGS);
      if (flag_copy == NULL) {
        die("out of memory", NULL, NULL);
      }
    }
    child_argv = (char **)calloc((size_t)argc + flag_count + 3, sizeof(char *));
    if (child_argv == NULL) {
      die("out of memory", NULL, NULL);
    }
    out_index = 0;
    child_argv[out_index++] = node_path;
    if (flag_copy != NULL) {
      for (cursor = strtok(flag_copy, " "); cursor != NULL; cursor = strtok(NULL, " ")) {
        child_argv[out_index++] = cursor;
      }
    }
    child_argv[out_index++] = entry;
    for (i = 1; i < argc; i++) {
      child_argv[out_index++] = argv[i];
    }
    child_argv[out_index] = NULL;
  }

  execv(node_path, child_argv);

  die("execv failed: %s (%s)", node_path, strerror(errno));
  return 127; /* not reached */
}
