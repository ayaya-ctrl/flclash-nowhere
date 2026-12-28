#!/bin/bash
# Build libconcord.so (arm64-v8a) from the Nowhere-patched Concord tree.
#
# Mirrors FlClash's official core build minus tsnet/Go: the official
# libconcord_tsnet.so is kept from the official APK (see swap-and-sign.sh,
# which pins its SHA-256), so no Go toolchain is needed here.
#
# Defaults reproduce the nowhere15 build in this repository's layout:
#   bash packaging/build-libconcord.sh
# (invoked via bash explicitly: the publish channel does not
# preserve git file modes, so the scripts land as 100644)
# Everything is parameterised for the next rebase; see --help.
#
# Toolchain pins (asserted, build fails on mismatch):
#   Android NDK r28c (Pkg.Revision 28.2.13676358), minSdk 24 clang
#   Rust: the channel pinned by <concord>/rust-toolchain.toml (1.100.0 for
#         the 0.9.7 baseline), resolved through rustup inside the tree.
#         Note the host's default rustc may be newer (1.100.1 was the host
#         default for nowhere4-6); what matters is the version rustup
#         selects inside the Concord tree, and that is what is asserted.
#
# Source identity (asserted, build fails on mismatch): the Concord tree
# must be a git checkout at EXPECTED_CONCORD_COMMIT (the FlClash 0.9.7
# submodule commit) whose worktree content is exactly the baseline
# plus nowhere-concord-097.patch: the patch is applied to a
# temporary index seeded from HEAD and every tracked file must
# match the resulting blob hash and mode, so an extra edit inside
# a patch-touched file outside its hunks, or a chmod, fails (path
# set + `git apply --reverse --check` alone could not see those).
# The changed/staged/untracked path set must also equal the
# patch's path set, ignored files anywhere in the tree fail
# (except a build-output whitelist: target/, target-*/, fuzz/target/,
# vendor/h2-tests/target/, *.profraw/*.profdata), and git's hiding
# mechanisms are rejected outright -- .git/info/exclude or
# info/attributes with active lines, skip-worktree/assume-unchanged
# index flags, sparse checkout, replace refs, grafts, any
# .git/config key outside an allowlist of clone/actions-checkout
# keys (fsmonitor, hooks, filter drivers, include.path,
# core.alternateRefsCommand, core.autocrlf, ... all fail), a
# non-empty objects/info/alternates, and a .cargo/config in any
# ancestor directory (cargo config discovery walks ancestors).
# A missing patch file is a
# failure, not a downgrade to marker files. Inherited environment
# that could redirect the build (RUSTC_WRAPPER, RUSTC, CC/CFLAGS,
# CMAKE_*, GIT_DIR, PYTHONPATH, LD_PRELOAD, ...) is unset before
# anything runs, the build uses a fresh isolated CARGO_TARGET_DIR
# (a pre-seeded target/ is never reused), and a $CARGO_HOME config
# fails the build unless --allow-cargo-home-config is given. This
# stops an arbitrary or stale tree from being built and later signed
# as a release by accident; it is a consistency check, not
# provenance -- it cannot prove who built a library, and the build
# record it feeds is unsigned. The record therefore states what was
# actually asserted: allow-flags, env-overrides, pin-overrides,
# neutralized-env, the SHA-256 of both packaging scripts and of
# ci.yml when present, and release-grade. Release-grade is yes
# only when nothing was allowed and no pin was overridden past
# its default: any pin-class env/flag value that differs from the
# built-in default (baseline commit, patch file, tsnet pin, tree/
# NDK paths, NDK release/revision, toolchain hash pins including
# "none", SOURCE_DATE_EPOCH, a set CARGO_HOME/RUSTUP_HOME) is
# listed in pin-overrides and forces release-grade: no, as do a
# non-linux-x86_64 host (hash pins are linux-x86_64 values) and a
# host tool (cmake/ninja/python3/git) whose hash differs from the
# recorded observation. The version label and --jobs are not pins
# and do not affect the grade. swap-and-sign.sh refuses a
# release-grade: no
# library unless --allow-unpinned. Use --allow-* only for local
# experiments, never releases. --check-source-only runs just the
# source checks and exits (no NDK or build needed); combining it
# with any --allow-* is an error, so a green check-only run can
# never be an allowed mismatch in disguise. "Full-pin" in a
# check-only report is only about the source pins; release-grade
# itself is determined by a real build/signing run. The Concord
# tree must be a full clone: partial/sparse clones are rejected
# (their config keys are outside the allowlist).
#
# Toolchain binary hashes: clang/ld.lld/llvm-ar/llvm-ranlib, the
# aarch64-linux-android24-clang{,++} wrappers, libc++_static.a,
# libc++abi.a, compiler-rt builtins, rustc, cargo and the target
# libstd rlib SHA-256 are recorded in the build record next to
# libconcord.so and, on linux-x86_64, asserted against the values
# observed from the toolchain that built the published releases
# (NDK r28c from dl.google.com, rustup-managed Rust 1.100.0;
# rustup itself verifies component hashes on install, and the NDK
# zip's official SHA-1 is in README). These are recorded
# observations, not vendor-published per-binary hashes -- no such
# list exists for the NDK or rustup components -- so they detect a
# changed toolchain, they do not prove a pristine one. Release-
# grade also presumes a trusted PATH: host tools are hashed after
# PATH resolution, so a hostile PATH entry is detected only where
# a recorded observation exists to differ from. Override
# with the matching EXPECTED_*_SHA256 ("none" skips that binary;
# either way the override is a pin-override, release-grade: no).
# Host tools (cmake/ninja/python3/git) are hashed before the
# source check runs (python3/git execute it) and recorded; a hash
# differing from the recorded observation does not fail the build
# but forces release-grade: no. Residual, stated plainly: the
# CARGO_HOME registry cache contents and PATH itself are not
# asserted (--locked pins crate checksums in Cargo.lock and cargo
# verifies downloads, but an already-extracted registry source
# tree is trusted as-is; tools are hashed after PATH resolution).
#
# tsnet pin: the official 0.9.7 arm64 libconcord_tsnet.so hashes to
# TSNET_SHA256 below. This is a packaging-time pin only, verified by
# swap-and-sign.sh against the library inside the official APK. It is
# deliberately NOT exported as CONCORD_TSNET_SHA256: upstream pins nothing
# on Android (crates/tsnet/build_plan.rs `pins()` excludes android, and a
# required build overrides the variable to empty), because the library
# ships inside the signed APK and is loaded by bare name through the
# Android linker namespace. Injecting a runtime pin would switch the
# loader to reading the bare filename relative to the working directory
# and staging a copy in the temp directory, which cannot find the
# APK-bundled library on Android and would break every Tailscale dial.
# --tsnet-runtime-pin exists only to experiment with that knowingly.
set -euo pipefail

# Signing secrets are never needed to build; do not let cargo build
# scripts inherit them from the caller's environment.
unset KEYSTORE_PASSWORD KEY_PASSWORD KEYSTORE_PASSWORD_FILE KEY_PASSWORD_FILE

# BEGIN shared-source-check (identical in build-libconcord.sh and
# swap-and-sign.sh; CI extracts this block from both and diffs it, so
# the two scripts cannot drift into different source checks)
#
# Source identity is a consistency check, not provenance: it shows
# the worktree is the pinned baseline plus exactly this patch, not
# who built or signed anything. "Exactly" is enforced against git's
# own hiding mechanisms, not just plain `git status`:
#   * ignored files anywhere in the tree fail, except an explicit
#     build-output whitelist (target/, target-*/, fuzz/target/,
#     vendor/h2-tests/target/, *.profraw/*.profdata). An ignored
#     crates/<x>/build.rs or .cargo/config.toml is therefore seen.
#   * .git/info/exclude and .git/info/attributes with any active
#     line fail (they hide/transform files outside the patch), as
#     does a sparse-checkout file.
#   * skip-worktree / assume-unchanged index flags fail
#     (`git ls-files -v` tags), as do unmerged entries and gitlinks
#     (submodules are not verified by this check).
#   * replace refs and grafts fail, and every git call runs with
#     GIT_NO_REPLACE_OBJECTS=1, no system/global config, and -c
#     overrides neutralising fsmonitor/hooks/excludes/attributes/
#     sparse-checkout/untracked-cache from the tree's own config.
#   * dangerous keys in the tree's .git/config (fsmonitor, hooks,
#     filter/diff/merge drivers, credential helpers, include.path,
#     aliases, ...) fail; the config is read with --no-includes so
#     reading it cannot itself pull in another file.
#   * a .cargo/config[.toml] in any ancestor directory of the tree
#     fails: cargo config discovery walks ancestors, so a config
#     next to (not in) the tree would otherwise inject rustc
#     wrappers or source replacement invisibly. The tree's own
#     tracked .cargo/config.toml is part of the baseline and is
#     covered by the path-set check.
#   * a patch/status path that is a symlink in the worktree while
#     the index records a regular file fails.
#   * content-exact, not just path-exact: the patch is applied to
#     a temporary index seeded from HEAD, and every tracked file
#     in the worktree must match the resulting entry's blob hash
#     and mode (100644/100755/120000) exactly. An extra edit
#     inside a patch-touched file but outside its hunks, a chmod
#     on any tracked file, or a filter-transformed file therefore
#     fails, as does a staged third version of any file (index
#     entries must equal the HEAD or the baseline+patch entry).
#     Files the patch deletes or renames away must be absent.
#   * the tree's .git/config (and config.worktree) is checked
#     against an allowlist, not a denylist: only keys a plain
#     clone or actions/checkout writes are accepted (core.filemode/
#     bare/sparseCheckout with safe values, remote.*.url/fetch,
#     branch.*.remote/merge, gc.auto=0, protocol.version,
#     extensions.worktreeConfig, sparseCheckoutCone, ...). Any
#     other key -- fsmonitor, hooks, filter drivers, include.path,
#     core.alternateRefsCommand, core.autocrlf/eol, credential
#     helpers, aliases, maintenance/trace2, ... -- fails, so a
#     future git config key cannot slip past a stale denylist.
#     Partial-clone keys (extensions.partialclone,
#     remote.*.promisor/partialclonefilter) are not allowlisted
#     either: a partial or sparse clone is not a supported input,
#     the Concord tree must be a full clone. A remote url using a
#     transport helper (any scheme::address, e.g. ext:: or fd::,
#     which makes git run git-remote-<scheme>) is rejected, and a
#     config section header must end the line (trailing comment
#     aside) -- trailing junk makes the line unparseable, hence
#     rejected, instead of being silently ignored.
#     Boolean values are parsed with git semantics (bare key =
#     true, empty = false, any non-zero integer = true, comments
#     and quoting honoured), so sparseCheckout=2 or "true" fails.
#     A non-empty .git/objects/info/alternates also fails. When
#     .git is a file or commondir points outside the tree (linked
#     worktree), the config/info/alternates checks follow it to
#     the common dir git itself reads; the content comparison
#     against HEAD blob hashes is what ultimately binds the tree.
# Inherited environment that could redirect the build or the
# signing tools (RUSTC_WRAPPER, JAVA_TOOL_OPTIONS, PYTHONPATH,
# GIT_DIR, LD_PRELOAD, ...) is unset before anything runs; the
# names that were present are recorded in the build/release
# record (neutralized-env), never their values.
fail() { echo "error: $*" >&2; exit 1; }
sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}
sha256_stdin() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | awk '{print $1}'
  else
    shasum -a 256 | awk '{print $1}'
  fi
}
# Absolute path of a tool, ignoring shell functions (the git()
# wrapper below would otherwise make `command -v git` print "git"
# and the recorded git hash silently become "none").
tool_path() { type -P "$1" || true; }
canonical_path() { # lexical realpath; the path need not exist
  "${SOURCE_CHECK_PYTHON3:-python3}" -I -c \
    'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1"
}

NEUTRALIZED_ENV=""
neutralize_env() { # variable names to unset, recording presence
  local name
  for name in "$@"; do
    if [ -n "${!name+x}" ]; then
      case " $NEUTRALIZED_ENV " in
        *" $name "*) ;;
        *) NEUTRALIZED_ENV="${NEUTRALIZED_ENV:+$NEUTRALIZED_ENV }$name" ;;
      esac
      unset "$name"
    fi
  done
}
neutralize_env_prefixes() { # GIT_CONFIG_KEY_0, LD_*, DYLD_* style
  local name
  # shellcheck disable=SC2086 # word splitting of the name list is intended
  for name in ${!GIT_CONFIG_@} ${!LD_@} ${!DYLD_@} ${!BASH_FUNC_@}; do
    neutralize_env "$name"
  done
}
# Exported shell functions from the caller must not shadow tools.
unset -f git python3 zip unzip zipinfo java cargo rustc rustup \
  sha256sum shasum awk sed grep stat mktemp cp mv rm mkdir chmod touch \
  readlink comm sort head cat ls dirname basename uname tr date \
  cmake ninja make cc c++ clang printf echo cd test read export \
  local return exit eval exec source alias unalias type hash command \
  builtin jobs fg bg wait kill trap umask ulimit getopts shift set \
  unset readonly declare typeset let true false pwd 2>/dev/null || true

export GIT_NO_REPLACE_OBJECTS=1
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
export GIT_TERMINAL_PROMPT=0
git() {
  command git \
    -c core.fsmonitor= \
    -c core.hooksPath=/dev/null \
    -c core.excludesFile=/dev/null \
    -c core.attributesFile=/dev/null \
    -c core.untrackedCache=false \
    -c core.sparseCheckout=false \
    -c core.filemode=true \
    -c core.pager=cat \
    -c diff.external= \
    -c status.showUntrackedFiles=all \
    "$@"
}

is_lower_hex() { # value length
  case "$1" in *[!0-9a-f]*|'') return 1 ;; esac
  [ "${#1}" = "$2" ]
}
require_single_line() { # description value: records are line-based
  case "$2" in
    *$'\n'*|*$'\r'*) fail "$1 must not contain a newline" ;;
  esac
}
# Print "name=value" for each named variable that is set, joined by
# "; ". Values are single-line checked and must not contain ';'
# (the entry separator: a ';' inside a value would let one
# variable forge further env-overrides entries in the record);
# callers must only pass non-secret pin/parameter variables, never
# passwords.
env_overrides_record() {
  local name out=""
  for name in "$@"; do
    if [ -n "${!name+x}" ]; then
      require_single_line "environment variable $name" "${!name}"
      case "${!name}" in
        *';'*) fail "environment variable $name must not contain ';' (the env-overrides record separator)" ;;
      esac
      out="${out:+$out; }$name=${!name}"
    fi
  done
  printf '%s' "${out:-none}"
}
stat_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
stat_size() { stat -c %s "$1" 2>/dev/null || stat -f %z "$1"; }
stat_owner() { stat -c %u "$1" 2>/dev/null || stat -f %u "$1"; }
# Best-effort fsync of a file or directory (durability across a
# crash; the atomicity itself comes from rename/link below).
fsync_path() {
  "${SOURCE_CHECK_PYTHON3:-python3}" -I -c \
    'import os, sys; fd = os.open(sys.argv[1], os.O_RDONLY); os.fsync(fd); os.close(fd)' \
    "$1" 2>/dev/null || true
}
# Publish a staged temp file (already in dst's directory) as dst.
# force=1 renames over dst; force=0 hard-links, which fails
# atomically if dst appeared since the existence check, closing
# the check-then-publish TOCTOU (a racing file is never silently
# overwritten). The staged file is consumed either way.
publish_staged() { # tmp dst force
  local dir
  if [ -d "$2" ]; then
    # Renaming onto a directory would move the staged file inside
    # it instead of publishing it as dst; refuse even with force.
    rm -f "$1"
    return 1
  fi
  dir="$(dirname "$2")"
  if [ "$3" = 1 ]; then
    mv -f "$1" "$2"
  elif ln "$1" "$2" 2>/dev/null; then
    rm -f "$1"
  else
    rm -f "$1"
    return 1
  fi
  fsync_path "$dir"
}
# Copy src to dst atomically: write a temp file in dst's directory
# (mode 644, fsynced) and rename over dst, so a crash or a
# dangling symlink at dst can never leave a truncated output or
# write through the symlink, and the result is not mktemp's 600.
atomic_copy() { # src dst
  local tmp
  tmp="$(mktemp "$(dirname "$2")/.atomic-copy.XXXXXXXX")"
  cp "$1" "$tmp"
  chmod 644 "$tmp"
  fsync_path "$tmp"
  publish_staged "$tmp" "$2" 1
}
# Duplicated "key:" lines in a record file (records are
# first-line-wins when read, so any duplicate key is ambiguous).
# One record grammar everywhere: a key line is ^[^:[:space:]]+:
# (no space required after the colon; keys such as
# libc++-static-sha256 count), and record_value in
# swap-and-sign.sh matches the same "key:" prefix as a fixed
# string, so the duplicate check and the reader can never
# disagree about what a key line is.
record_duplicate_keys() { # file
  awk '/^[^:[:space:]]+:/ { sub(/:.*/, ""); print }' "$1" \
    | LC_ALL=C sort | uniq -d
}

verify_tree_matches_patch() { # concord-dir patch-file
  python3 -I - "$1" "$2" <<'PYEOF'
import hashlib, os, re, stat, subprocess, sys, tempfile

tree = sys.argv[1]
patch = os.path.abspath(sys.argv[2])
env = dict(os.environ)
for name in list(env):
    if name.startswith(("GIT_CONFIG_KEY_", "GIT_CONFIG_VALUE_")) or name in (
            "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR",
            "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
            "GIT_NAMESPACE", "GIT_PREFIX", "GIT_CEILING_DIRECTORIES",
            "GIT_DISCOVERY_ACROSS_FILESYSTEM", "GIT_LITERAL_PATHSPECS"):
        del env[name]
env.update(GIT_NO_REPLACE_OBJECTS="1", GIT_CONFIG_NOSYSTEM="1",
           GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_SYSTEM="/dev/null",
           GIT_TERMINAL_PROMPT="0")
# The caller resolves and hashes python3/git before invoking this
# check and passes the absolute git path in; fall back to PATH.
GIT = [os.environ.get("SOURCE_CHECK_GIT") or "git",
       "-c", "core.fsmonitor=", "-c", "core.hooksPath=/dev/null",
       "-c", "core.excludesFile=/dev/null",
       "-c", "core.attributesFile=/dev/null",
       "-c", "core.untrackedCache=false", "-c", "core.sparseCheckout=false",
       "-c", "core.filemode=true", "-c", "core.pager=cat",
       "-c", "diff.external=", "-c", "status.showUntrackedFiles=all"]

def git(*args):
    proc = subprocess.run([*GIT, "-C", tree, *args], env=env,
                          capture_output=True)
    if proc.returncode != 0:
        print(f"error: git {' '.join(args)} failed: "
              f"{proc.stderr.decode('utf-8', 'replace').strip()}",
              file=sys.stderr)
        sys.exit(1)
    return proc.stdout

def records(raw):
    return [rec for rec in raw.split(b"\0") if rec]

def show(paths):
    return ", ".join(sorted(p.decode("utf-8", "surrogateescape")
                            for p in paths)[:20])

problems = []

# --- git metadata that can hide or rewrite the tree -------------------
# Locate the git dir from the filesystem, before running git at
# all: the config/info checks below must see the files as they are,
# not after any git invocation has had a chance to act on them.
dot_git = os.path.join(tree, ".git")
if os.path.isdir(dot_git):
    git_dir = dot_git
elif os.path.isfile(dot_git):
    with open(dot_git, "rb") as fh:
        git_dir = fh.read().decode("utf-8", "surrogateescape").strip()
    git_dir = git_dir.removeprefix("gitdir:").strip()
    if not os.path.isabs(git_dir):
        git_dir = os.path.normpath(os.path.join(tree, git_dir))
else:
    problems.append(f"no .git directory or file in {tree}")
    git_dir = dot_git
common_dir = git_dir
commondir_file = os.path.join(git_dir, "commondir")
if os.path.isfile(commondir_file):
    with open(commondir_file, "rb") as fh:
        common_dir = fh.read().decode(
            "utf-8", "surrogateescape").strip()
    if not os.path.isabs(common_dir):
        common_dir = os.path.normpath(os.path.join(git_dir, common_dir))
for base in {git_dir, common_dir}:
    for name in ("info/exclude", "info/attributes"):
        path = os.path.join(base, name)
        if os.path.isfile(path):
            with open(path, "rb") as fh:
                active = [ln for ln in fh.read().splitlines()
                          if ln.strip() and not ln.lstrip().startswith(b"#")]
            if active:
                problems.append(
                    f"{path} has {len(active)} active line(s); "
                    "info/exclude and info/attributes can hide or "
                    "transform files outside the patch")
    grafts = os.path.join(base, "info/grafts")
    if os.path.isfile(grafts) and os.path.getsize(grafts) > 0:
        problems.append(f"{grafts} is non-empty (grafts rewrite history)")
    sparse = os.path.join(base, "info/sparse-checkout")
    if os.path.isfile(sparse) and os.path.getsize(sparse) > 0:
        problems.append(f"{sparse} exists (sparse checkout hides files)")
    alternates = os.path.join(base, "objects/info/alternates")
    if os.path.isfile(alternates):
        with open(alternates, "rb") as fh:
            active = [ln for ln in fh.read().splitlines()
                      if ln.strip() and not ln.lstrip().startswith(b"#")]
        if active:
            problems.append(
                f"{alternates} is non-empty (objects could come "
                "from outside the tree)")

# The tree's own config, parsed directly so an include.path
# cannot pull in a second file while we inspect it, and checked
# against an allowlist: only keys a plain clone or
# actions/checkout writes are accepted. A denylist inevitably
# misses the next dangerous key (core.alternateRefsCommand ran a
# command and passed the old denylist); an unknown key here is a
# failure with the key named, never a silent pass.
def parse_config_value(raw):
    # Git config value: comments (# or ;) outside quotes end the
    # value, double-quoted segments are literal, backslash escapes
    # are \n \t \b \\" \\ (anything else is a git error).
    out, i, quoted = [], 0, False
    while i < len(raw):
        ch = raw[i]
        if ch == '"':
            quoted = not quoted
            i += 1
        elif ch == "\\" and i + 1 < len(raw):
            nxt = raw[i + 1]
            out.append({"n": "\n", "t": "\t", "b": "\b"}.get(nxt, nxt))
            i += 2
        elif ch in "#;" and not quoted:
            break
        else:
            out.append(ch)
            i += 1
    if quoted:
        return None  # unterminated quote: fail closed
    return "".join(out).strip()

def parse_config(path):
    # Returns [(key, value-or-None)]; None is a bare key (git-true),
    # "" an explicit empty value (git-false). Section and key names
    # are case-insensitive, subsection names are not. Unparseable
    # lines become a ("<unparseable>", line) entry so they fail the
    # allowlist instead of being skipped.
    entries, section = [], ""
    with open(path, "rb") as fh:
        raw_lines = fh.read().decode("utf-8", "surrogateescape").splitlines()
    lines, buf = [], ""
    for raw_line in raw_lines:
        # A trailing backslash continues the value on the next line.
        if raw_line.endswith("\\") and not raw_line.endswith("\\\\"):
            buf += raw_line[:-1]
            continue
        lines.append(buf + raw_line)
        buf = ""
    if buf:
        lines.append(buf)
    for raw_line in lines:
        line = raw_line.strip()
        if not line or line[0] in "#;":
            continue
        if line.startswith("["):
            m = re.match(r'\[([A-Za-z0-9.-]+)(?:[ \t]+"((?:[^"\\]|\\.)*)")?\]'
                         r'[ \t]*([#;].*)?$', line)
            if not m:
                entries.append(("<unparseable>", line))
                continue
            section = m.group(1).lower()
            if m.group(2) is not None:
                section += "." + m.group(2).replace('\\"', '"') \
                                          .replace("\\\\", "\\")
            continue
        m = re.match(r"([A-Za-z][A-Za-z0-9-]*)[ \t]*(?:=(.*))?$", line)
        if not m or not section:
            entries.append(("<unparseable>", line))
            continue
        value = None if m.group(2) is None else parse_config_value(m.group(2))
        entries.append((f"{section}.{m.group(1).lower()}", value))
    return entries

def git_bool(value):
    # True/False with git semantics, or None for a non-boolean.
    if value is None:
        return True
    lowered = value.lower()
    if lowered in ("true", "yes", "on"):
        return True
    if lowered in ("false", "no", "off", ""):
        return False
    if re.fullmatch(r"[+-]?[0-9]+", value):
        return int(value) != 0
    return None

# Value constraints for allowlisted keys: "bool-true", "bool-false",
# "bool" (either, but must parse), "version" (0/1/2), "any".
CONFIG_ALLOW = {
    "core.repositoryformatversion": "version",
    "core.filemode": "bool-true",     # false would hide chmod from status
    "core.bare": "bool-false",
    "core.logallrefupdates": "bool",
    # actions/checkout writes sparseCheckout=false +
    # sparseCheckoutCone=true into config.worktree even for a full
    # checkout; false hides nothing and cone alone is inert while
    # sparse is off (the info/sparse-checkout file check stays).
    # Any true-ish value -- true, yes, on, 1, 2, "true", a bare
    # key -- fails.
    "core.sparsecheckout": "bool-false",
    "core.sparsecheckoutcone": "bool",
    # actions/checkout also writes index.sparse=false into
    # config.worktree when disabling sparse checkout; a sparse
    # index collapses out-of-cone directories and can hide files
    # from status, so only the disabled form is allowlisted.
    "index.sparse": "bool-false",
    # Every git call here runs with -c core.untrackedCache=false,
    # so a cached untracked listing cannot hide files.
    "core.untrackedcache": "bool",
    # Only makes git read config.worktree, whose keys are checked
    # here too; other extensions.* are not allowlisted.
    "extensions.worktreeconfig": "bool",
    # actions/checkout sets protocol.version=2 for its fetch;
    # inert for the local git calls here, unlike protocol.allow.
    "protocol.version": "version",
    # actions/checkout sets gc.auto=0; only the disabled form is
    # allowlisted (an enabled gc could run during a git call).
    "gc.auto": "bool-false",
    "init.defaultbranch": "any",
    "user.name": "any",
    "user.email": "any",
}
def config_key_allowed(key, value):
    rule = CONFIG_ALLOW.get(key)
    if rule is None:
        # remote.<name>.url/fetch, branch.<name>.remote/merge from
        # a plain clone; the name itself may contain dots.
        if re.fullmatch(r"remote\..+\.(url|fetch)", key):
            rule = "any"
            if key.endswith(".url") and value and re.match(
                    r"[A-Za-z][A-Za-z0-9+.-]*::", value.strip()):
                # scheme::address is git's transport-helper syntax
                # (ext::, fd::, ...): git runs git-remote-<scheme>.
                return False
        elif re.fullmatch(r"branch\..+\.(remote|merge)", key):
            rule = "any"
        elif key.startswith("core.untrackedcache."):
            rule = "any"
        else:
            return False
    if rule == "any":
        return value is not None
    if rule == "version":
        return value in ("0", "1", "2")
    parsed = git_bool(value)
    if parsed is None:
        return False
    if rule == "bool-true":
        return parsed
    if rule == "bool-false":
        return not parsed
    return True

for base in {git_dir, common_dir}:
    for name in ("config", "config.worktree"):
        path = os.path.join(base, name)
        if not os.path.isfile(path):
            continue
        for key, value in parse_config(path):
            if not config_key_allowed(key, value):
                problems.append(
                    f"git config key not in allowlist in {path}: "
                    f"{key}={value!r} (only clone/actions-checkout "
                    "keys are accepted; remove it from the tree "
                    "config or move it to your global config)")

replace_refs = git("for-each-ref", "--format=%(refname)",
                   "refs/replace/").decode().splitlines()
if replace_refs:
    problems.append(f"replace refs present: {', '.join(replace_refs[:5])}")

# --- ancestor .cargo/config (cargo discovery walks ancestors) ---------
# The one ancestor config that may be explicitly allowed is the
# CARGO_HOME config itself (build --allow-cargo-home-config, recorded
# in the build record); any other ancestor .cargo always fails.
cargo_home = os.path.realpath(os.environ.get(
    "CARGO_HOME") or os.path.join(os.path.expanduser("~"), ".cargo"))
allow_cargo_home = os.environ.get(
    "SOURCE_CHECK_ALLOW_CARGO_HOME_CONFIG") == "1"
ancestor = os.path.dirname(os.path.abspath(tree))
while True:
    for name in ("config.toml", "config"):
        candidate = os.path.join(ancestor, ".cargo", name)
        if (allow_cargo_home
                and os.path.realpath(os.path.dirname(candidate))
                == cargo_home):
            continue
        if os.path.isfile(candidate):
            problems.append(
                f"ancestor cargo config {candidate} would redirect "
                "the build (cargo walks ancestor directories)")
    parent = os.path.dirname(ancestor)
    if parent == ancestor:
        break
    ancestor = parent

# --- index flags: skip-worktree / assume-unchanged / unmerged ---------
index_modes = {}
index_entries = {}
for rec in records(git("ls-files", "-s", "-z")):
    meta, _, path = rec.partition(b"\t")
    fields = meta.split(b" ")
    mode = fields[0]
    index_modes[path] = mode
    if len(fields) >= 2:
        index_entries[path] = (mode, fields[1])
    if mode == b"160000":
        problems.append(
            f"gitlink (submodule) in index, not verified: "
            f"{path.decode('utf-8', 'surrogateescape')}")
for rec in records(git("ls-files", "-v", "-z")):
    tag, path = rec[:1], rec[2:]
    if tag == b"S" or tag == b"s" or tag.islower():
        problems.append(
            f"skip-worktree/assume-unchanged flag on "
            f"{path.decode('utf-8', 'surrogateescape')}")
    elif tag == b"M":
        problems.append(
            f"unmerged index entry: "
            f"{path.decode('utf-8', 'surrogateescape')}")

# --- patch path set vs worktree status path set -----------------------
patch_paths = set()
copy_sources = set()
summary = git("apply", "--summary", patch).decode(
    "utf-8", "surrogateescape")
for line in summary.splitlines():
    m = re.match(r"\s*copy (.+) => (.+) \(\d+%\)$", line)
    if m:
        copy_sources.add(m.group(1).encode())
recs = records(git("apply", "--numstat", "-z", patch))
at = 0
while at < len(recs):
    fields = recs[at].split(b"\t", 2)
    at += 1
    if len(fields) < 3:
        continue
    if fields[2]:
        patch_paths.add(fields[2])
    else:
        # Rename/copy: old and new names follow as their own records.
        for _ in range(2):
            if at < len(recs):
                patch_paths.add(recs[at])
                at += 1
if not patch_paths:
    problems.append("patch touches no paths")

status_paths = set()
recs = records(git("status", "--porcelain=v1", "-z",
                   "--untracked-files=all"))
at = 0
while at < len(recs):
    rec = recs[at]
    at += 1
    status_paths.add(rec[3:])
    if b"R" in rec[:2] or b"C" in rec[:2]:
        if at < len(recs):
            status_paths.add(recs[at])
            at += 1

extra = status_paths - patch_paths
# A copy source is unchanged in the worktree, so it legitimately
# does not appear in status; it stays allowed if it does appear.
missing = patch_paths - status_paths - copy_sources
if extra:
    problems.append(f"files changed outside the patch: {show(extra)}")
if missing:
    problems.append(f"patch files not changed in the tree: {show(missing)}")

# --- ignored files anywhere, minus the build-output whitelist ---------
IGNORED_OK = re.compile(
    rb"^(target/|target-[^/]+/|fuzz/target/|vendor/h2-tests/target/)"
    rb"|(^|/)[^/]+\.prof(raw|data)$")
ignored = [p for p in records(git("ls-files", "--others", "--ignored",
                                  "--exclude-standard", "--directory",
                                  "-z"))
           if not IGNORED_OK.search(p)]
if ignored:
    problems.append(
        f"ignored files outside the build-output whitelist "
        f"(target/, target-*/, fuzz/target/, vendor/h2-tests/target/, "
        f"*.profraw/*.profdata): {show(ignored)}")

# --- symlink substitution on a path the index calls a regular file ----
for path in sorted(patch_paths | status_paths):
    full = os.path.join(tree, path.decode("utf-8", "surrogateescape"))
    if os.path.islink(full) and index_modes.get(path) not in (b"120000",):
        problems.append(
            f"worktree path is a symlink but the index records "
            f"{index_modes.get(path, b'untracked').decode()}: "
            f"{path.decode('utf-8', 'surrogateescape')}")

# --- content-exact: worktree bytes+modes vs baseline+patch ------------
# Path-set equality plus reverse-check cannot see an extra edit
# inside a patch-touched file outside its hunks, or a chmod.
# Apply the patch to a temporary index seeded from HEAD and
# compare every tracked worktree file against the resulting
# entry's blob hash and mode. This also covers files the patch
# does not touch (a filter-transformed or chmodded baseline file
# fails even if status is clean).
def parse_entries(raw, with_type):
    entries = {}
    for rec in records(raw):
        meta, _, path = rec.partition(b"\t")
        fields = meta.split(b" ")
        if with_type:
            # ls-tree: "<mode> <type> <oid>"
            if len(fields) >= 3 and fields[1] == b"blob":
                entries[path] = (fields[0], fields[2])
        elif len(fields) >= 2:
            # ls-files -s: "<mode> <oid> <stage>"
            entries[path] = (fields[0], fields[1])
    return entries

head_entries = parse_entries(git("ls-tree", "-r", "-z", "HEAD"), True)
expected_entries = None
tmp_fd, tmp_index = tempfile.mkstemp(prefix="source-check-index-")
os.close(tmp_fd)
os.unlink(tmp_index)
try:
    tmp_env = dict(env, GIT_INDEX_FILE=tmp_index)
    def git_tmp(*args):
        proc = subprocess.run([*GIT, "-C", tree, *args], env=tmp_env,
                              capture_output=True)
        return proc
    proc = git_tmp("read-tree", "HEAD")
    if proc.returncode != 0:
        problems.append("could not seed a temporary index from HEAD: "
                        + proc.stderr.decode("utf-8", "replace").strip())
    else:
        proc = git_tmp("apply", "--cached", "--", patch)
        if proc.returncode != 0:
            problems.append(
                "patch does not apply cleanly to the HEAD index "
                "(tree identity cannot be established): "
                + proc.stderr.decode("utf-8", "replace").strip())
        else:
            proc = git_tmp("ls-files", "-s", "-z")
            if proc.returncode != 0:
                problems.append("could not list the temporary index: "
                                + proc.stderr.decode(
                                    "utf-8", "replace").strip())
            else:
                expected_entries = parse_entries(proc.stdout, False)
finally:
    for suffix in ("", ".lock"):
        try:
            os.unlink(tmp_index + suffix)
        except OSError:
            pass

if expected_entries is not None:
    obj_format = git("rev-parse", "--show-object-format") \
        .decode().strip()
    hash_new = hashlib.sha256 if obj_format == "sha256" else hashlib.sha1
    mismatched = []
    for path in sorted(expected_entries):
        want_mode, want_oid = expected_entries[path]
        full = os.path.join(tree, path.decode("utf-8", "surrogateescape"))
        try:
            st = os.lstat(full)
        except OSError:
            mismatched.append(path + b" (missing)")
            continue
        if stat.S_ISLNK(st.st_mode):
            got_mode = b"120000"
            data = os.readlink(full).encode("utf-8", "surrogateescape")
            digest = hash_new(b"blob " + str(len(data)).encode()
                              + b"\0" + data)
        elif stat.S_ISREG(st.st_mode):
            got_mode = b"100755" if st.st_mode & 0o111 else b"100644"
            digest = hash_new(b"blob " + str(st.st_size).encode() + b"\0")
            with open(full, "rb") as fh:
                for chunk in iter(lambda: fh.read(1 << 20), b""):
                    digest.update(chunk)
        else:
            mismatched.append(path + b" (not a regular file or symlink)")
            continue
        if got_mode != want_mode:
            mismatched.append(path + b" (mode " + got_mode
                              + b", expected " + want_mode + b")")
        elif digest.hexdigest().encode() != want_oid:
            mismatched.append(path + b" (content differs from "
                              b"baseline+patch)")
    # Files the patch deletes or renames away must be absent; a
    # leftover identical to HEAD is invisible to status.
    for path in sorted(set(head_entries) - set(expected_entries)):
        full = os.path.join(tree, path.decode("utf-8", "surrogateescape"))
        if os.path.lexists(full):
            mismatched.append(path + b" (deleted by patch but present)")
    if mismatched:
        problems.append(
            "worktree content is not exactly baseline + patch: "
            + show(mismatched))
    # A staged entry must be the HEAD or the baseline+patch
    # version, never a third version; a baseline file dropped
    # from the index is likewise a different tree.
    staged_third = [p for p, entry in index_entries.items()
                    if entry != head_entries.get(p)
                    and entry != expected_entries.get(p)]
    if staged_third:
        problems.append(
            "staged index entries match neither HEAD nor "
            "baseline+patch: " + show(staged_third))
    dropped = [p for p in head_entries
               if p in expected_entries and p not in index_entries]
    if dropped:
        problems.append(
            "baseline files missing from the index: " + show(dropped))

if problems:
    for problem in problems:
        print(f"error: {problem}", file=sys.stderr)
        if os.environ.get("GITHUB_ACTIONS") == "true":
            # Surface as a workflow annotation so the failure
            # reason is visible without downloading job logs.
            print("::error title=source check::"
                  + problem.replace("%", "%25")
                           .replace("\r", "%0D").replace("\n", "%0A"))
    sys.exit(1)
tracked = len(expected_entries) if expected_entries is not None else 0
print(f"source: worktree is exactly baseline + patch "
      f"({len(patch_paths)} patch paths, {tracked} tracked files "
      f"blob-hash+mode verified; ignored files, index flags, "
      f"replace refs, git config allowlist and ancestor .cargo "
      f"checked)")
PYEOF
}
# END shared-source-check

# Environment that could redirect the compiler, linker, cmake,
# bindgen, git or python3 invisibly. Unset before anything runs;
# the names present are recorded (neutralized-env), never values.
# Variables this script sets itself below (CC_aarch64_*, CFLAGS_*,
# CARGO_TARGET_*_LINKER/RUSTFLAGS, CMAKE_TOOLCHAIN_FILE_*,
# BINDGEN_EXTRA_CLANG_ARGS_*, CONCORD_*) are overwritten there, so
# they are listed here only to record that the caller set them.
neutralize_env_prefixes
neutralize_env \
  GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_PREFIX \
  GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM \
  GIT_LITERAL_PATHSPECS GIT_PAGER GIT_EXTERNAL_DIFF GIT_SSH GIT_SSH_COMMAND \
  GIT_ASKPASS GIT_CONFIG GIT_CONFIG_COUNT \
  PYTHONPATH PYTHONHOME PYTHONSTARTUP PYTHONBREAKPOINT PYTHONINSPECT \
  PYTHONUSERBASE JAVA_TOOL_OPTIONS JDK_JAVA_OPTIONS _JAVA_OPTIONS \
  ZIPOPT UNZIP CLASSPATH BASH_ENV ENV CDPATH \
  RUSTC RUSTC_WRAPPER RUSTC_WORKSPACE_WRAPPER RUSTDOC RUSTDOCFLAGS \
  RUSTFLAGS CARGO_ENCODED_RUSTFLAGS CARGO_BUILD_RUSTFLAGS \
  RUSTUP_TOOLCHAIN CARGO CARGO_BUILD_TARGET CARGO_BUILD_RUSTC \
  CARGO_TARGET_DIR CARGO_INCREMENTAL CARGO_BUILD_JOBS \
  CC CXX CFLAGS CXXFLAGS CPPFLAGS LDFLAGS AR RANLIB LD NM STRIP OBJCOPY \
  TARGET_CC TARGET_CXX TARGET_AR TARGET_RANLIB HOST_CC HOST_CXX \
  CC_aarch64_linux_android CXX_aarch64_linux_android \
  AR_aarch64_linux_android RANLIB_aarch64_linux_android \
  CFLAGS_aarch64_linux_android CXXFLAGS_aarch64_linux_android \
  CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER \
  CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS \
  CMAKE_TOOLCHAIN_FILE CMAKE_GENERATOR CMAKE_PREFIX_PATH CMAKE_ARGS \
  CMAKE_TOOLCHAIN_FILE_aarch64_linux_android \
  BINDGEN_EXTRA_CLANG_ARGS BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android \
  PKG_CONFIG PKG_CONFIG_PATH PKG_CONFIG_LIBDIR \
  OPENSSL_DIR OPENSSL_LIB_DIR OPENSSL_INCLUDE_DIR BORINGSSL_PATH \
  AWS_LC_SYS_NO_JITTER_ENTROPY CONCORD_TSNET_SHA256 \
  CONCORD_TSNET_REQUIRED CONCORD_DIST_RELEASE CONCORD_PRODUCT_NAME \
  BORING_BSSL_RUST_CPPLIB ZERO_AR_DATE

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

VERSION="${NOWHERE_VERSION:-nowhere15}"
CONCORD_DIR="${CONCORD_DIR:-$ROOT_DIR/concord-097}"
NDK="${ANDROID_NDK_HOME:-$SCRIPT_DIR/toolchain/android-ndk-r28c}"
JOBS="${JOBS:-2}"
EXPECTED_NDK_RELEASE="${EXPECTED_NDK_RELEASE:-r28c}"
EXPECTED_NDK_REVISION="${EXPECTED_NDK_REVISION:-28.2.13676358}"
TSNET_SHA256="${TSNET_SHA256:-8fc72e13664da287fad68747ccacec9e9f5a172776429c6edaa9ea623f6b9a24}"
TSNET_RUNTIME_PIN=0
ALLOW_TOOLCHAIN_MISMATCH=0
ALLOW_SOURCE_MISMATCH=0
ALLOW_CARGO_HOME_CONFIG=0
CHECK_SOURCE_ONLY=0
EXPECTED_CONCORD_COMMIT="${EXPECTED_CONCORD_COMMIT:-75f4014f32e149732979cf167485820199263400}"
PATCH_FILE="${PATCH_FILE:-}"  # default: ../nowhere-concord-097.patch if present
# Built-in pin defaults. A final pin value differing from its
# default (however it was set: env or flag) is a pin-override and
# forces release-grade: no. The version label and --jobs are not
# pins. Observed linux-x86_64 toolchain binary hashes (see
# header); other hosts record hashes without asserting and are
# never release-grade.
DEFAULT_CONCORD_COMMIT="75f4014f32e149732979cf167485820199263400"
DEFAULT_TSNET_SHA256="8fc72e13664da287fad68747ccacec9e9f5a172776429c6edaa9ea623f6b9a24"
DEFAULT_NDK_RELEASE="r28c"
DEFAULT_NDK_REVISION="28.2.13676358"
DEFAULT_SOURCE_DATE_EPOCH="315532800"
DEFAULT_CLANG_SHA256="6156dd4e5e466333197a00b8d20bca72c292186643b749dcaaa3aa9164afb1de"
EXPECTED_CLANG_SHA256="${EXPECTED_CLANG_SHA256:-$DEFAULT_CLANG_SHA256}"
DEFAULT_LLD_SHA256="0bb0398c038e4c8b5e01e61061f6d9349961fb495efb4cbf2552e36058acf0be"
EXPECTED_LLD_SHA256="${EXPECTED_LLD_SHA256:-$DEFAULT_LLD_SHA256}"
DEFAULT_RUSTC_SHA256="5073422953727c9427a76b7fce03aa9404da46315e5a1e4965389512a41e8db0"
EXPECTED_RUSTC_SHA256="${EXPECTED_RUSTC_SHA256:-$DEFAULT_RUSTC_SHA256}"
DEFAULT_CARGO_SHA256="84d55d77232a921da96bcf2e1f78532ef5c5221803aae4448d9e220d48ebd808"
EXPECTED_CARGO_SHA256="${EXPECTED_CARGO_SHA256:-$DEFAULT_CARGO_SHA256}"
DEFAULT_LLVM_AR_SHA256="fca4e66c591578b67dbd10e17e1112dc06fc02b202753bf91b4d2460083ab09e"
EXPECTED_LLVM_AR_SHA256="${EXPECTED_LLVM_AR_SHA256:-$DEFAULT_LLVM_AR_SHA256}"
DEFAULT_LLVM_RANLIB_SHA256="fca4e66c591578b67dbd10e17e1112dc06fc02b202753bf91b4d2460083ab09e"
EXPECTED_LLVM_RANLIB_SHA256="${EXPECTED_LLVM_RANLIB_SHA256:-$DEFAULT_LLVM_RANLIB_SHA256}"
DEFAULT_CLANG_WRAPPER_SHA256="2c82f72dd2090b3f3a1ac2aa84644fd8ebe2afdb4a4bb8700e430766e1acc368"
EXPECTED_CLANG_WRAPPER_SHA256="${EXPECTED_CLANG_WRAPPER_SHA256:-$DEFAULT_CLANG_WRAPPER_SHA256}"
DEFAULT_CLANGXX_WRAPPER_SHA256="cf489e3486ede2515e94dc69adc641daf2b0f8fd5abe8ad71f475dae5db52976"
EXPECTED_CLANGXX_WRAPPER_SHA256="${EXPECTED_CLANGXX_WRAPPER_SHA256:-$DEFAULT_CLANGXX_WRAPPER_SHA256}"
DEFAULT_LIBCXX_STATIC_SHA256="111648eb99781b8a734f3557aa1bd1efbd875af6b35b545eae1d89d75cd41b2a"
EXPECTED_LIBCXX_STATIC_SHA256="${EXPECTED_LIBCXX_STATIC_SHA256:-$DEFAULT_LIBCXX_STATIC_SHA256}"
DEFAULT_LIBCXXABI_SHA256="da34de171d83e7e9fb0d7b99ce9b0ac88ce5368dd3b581efe13971ef6152edbe"
EXPECTED_LIBCXXABI_SHA256="${EXPECTED_LIBCXXABI_SHA256:-$DEFAULT_LIBCXXABI_SHA256}"
DEFAULT_COMPILER_RT_SHA256="9c94855d5c2e6db3797dc4b45fc4122927bd508944ac8ca4f4519c68a58f2ab1"
EXPECTED_COMPILER_RT_SHA256="${EXPECTED_COMPILER_RT_SHA256:-$DEFAULT_COMPILER_RT_SHA256}"
DEFAULT_LIBSTD_SHA256="6859274834401c7d2e2c866a2deeb60bfd9c48d78175b4909f3f811d27b4eb91"
EXPECTED_LIBSTD_SHA256="${EXPECTED_LIBSTD_SHA256:-$DEFAULT_LIBSTD_SHA256}"
# Host-tool observations: mismatch downgrades the grade, not fail.
DEFAULT_CMAKE_SHA256="1c5227af4edd22d8d689def545e18ee458260c0fd579eba2187967f38817e638"
EXPECTED_CMAKE_SHA256="${EXPECTED_CMAKE_SHA256:-$DEFAULT_CMAKE_SHA256}"
DEFAULT_NINJA_SHA256="none"
EXPECTED_NINJA_SHA256="${EXPECTED_NINJA_SHA256:-$DEFAULT_NINJA_SHA256}"
DEFAULT_PYTHON3_SHA256="e50d468e8b0adfb05733f5b87b3cff34829c4a8c1aea50c865aa8bdfe4bb150f"
EXPECTED_PYTHON3_SHA256="${EXPECTED_PYTHON3_SHA256:-$DEFAULT_PYTHON3_SHA256}"
DEFAULT_GIT_SHA256="41040e9fffe9eefc91874180433f8bded8e0324a20bf76d8969c64eb2bd75c27"
EXPECTED_GIT_SHA256="${EXPECTED_GIT_SHA256:-$DEFAULT_GIT_SHA256}"
# Fixed default so zip entry timestamps and embedded build stamps do not
# depend on when the build ran (1980-01-01T00:00:00Z, the zip epoch).
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-315532800}"

usage() {
  cat <<'EOF'
Usage: build-libconcord.sh [options]
  --version <nowhereN>     release label (default: nowhere15, env NOWHERE_VERSION)
  --concord-dir <dir>      patched Concord tree (default: ../concord-097, env CONCORD_DIR)
  --ndk <dir>              Android NDK r28c (default: env ANDROID_NDK_HOME or
                           ./toolchain/android-ndk-r28c next to this script)
  --jobs <n>               cargo -j (default: 2, env JOBS)
  --tsnet-sha256 <hex>     expected official libconcord_tsnet.so SHA-256
                           (packaging-time pin; recorded, verified at swap time)
  --tsnet-runtime-pin      EXPERIMENTAL: export CONCORD_TSNET_SHA256 into the
                           core. Breaks Tailscale library loading on Android
                           (see header comment); not used for releases.
  --expected-concord-commit <sha>
                           Concord baseline commit (default: 75f4014...63400,
                           env EXPECTED_CONCORD_COMMIT)
  --patch-file <path>      integration patch that must be applied exactly
                           (default: ../nowhere-concord-097.patch, env PATCH_FILE)
  --allow-source-mismatch  warn instead of failing on Concord commit /
                           patch-applied mismatch (experiments only)
  --allow-toolchain-mismatch
                           warn instead of failing on NDK/Rust version or
                           toolchain binary hash mismatch
  --allow-cargo-home-config
                           allow a $CARGO_HOME/config[.toml] (default:
                           its presence fails the build; it can redirect
                           sources/linker). Recorded; not release-grade.
  --check-source-only      run the source-identity checks (baseline
                           commit, patch applied, worktree exactly
                           baseline + patch incl. ignored files, index
                           flags, replace refs, git config, ancestor
                           .cargo) and exit; no build. Cannot be
                           combined with any --allow-* (exit 2).
Environment: SOURCE_DATE_EPOCH (default 315532800) is honoured and exported.
Pin/parameter environment overrides and every --allow-* are written to
the build record (env-overrides / pin-overrides / allow-flags /
release-grade, plus both packaging scripts' SHA-256); any pin value
differing from its built-in default forces release-grade: no. The
record is unsigned plain text, so it distinguishes a full-pin build
from an allowed one only for a reader who trusts the record itself.
--check-source-only with a pin override still runs, but reports
itself as NOT full-pin. "Full-pin" here is only about the source
pins: a check-only run does not determine release-grade (the
toolchain/host checks do not run), and its output says so.
EOF
}

need_arg() { # option-name remaining-argc
  if [ "$2" -lt 2 ]; then
    echo "error: option $1 requires a value" >&2
    usage >&2
    exit 2
  fi
}
while [ $# -gt 0 ]; do
  case "$1" in
    --version) need_arg "$1" $#; VERSION="$2"; shift 2 ;;
    --concord-dir) need_arg "$1" $#; CONCORD_DIR="$2"; shift 2 ;;
    --ndk) need_arg "$1" $#; NDK="$2"; shift 2 ;;
    --jobs) need_arg "$1" $#; JOBS="$2"; shift 2 ;;
    --tsnet-sha256) need_arg "$1" $#; TSNET_SHA256="$2"; shift 2 ;;
    --expected-concord-commit) need_arg "$1" $#; EXPECTED_CONCORD_COMMIT="$2"; shift 2 ;;
    --patch-file) need_arg "$1" $#; PATCH_FILE="$2"; shift 2 ;;
    --tsnet-runtime-pin) TSNET_RUNTIME_PIN=1; shift ;;
    --allow-source-mismatch) ALLOW_SOURCE_MISMATCH=1; shift ;;
    --allow-toolchain-mismatch) ALLOW_TOOLCHAIN_MISMATCH=1; shift ;;
    --allow-cargo-home-config) ALLOW_CARGO_HOME_CONFIG=1; shift ;;
    --check-source-only) CHECK_SOURCE_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

mismatch() {
  if [ "$ALLOW_TOOLCHAIN_MISMATCH" = 1 ]; then
    echo "warning: $* (--allow-toolchain-mismatch)" >&2
  else
    fail "$*"
  fi
}
source_mismatch() {
  if [ "$ALLOW_SOURCE_MISMATCH" = 1 ]; then
    echo "warning: $* (--allow-source-mismatch; do not sign this as a release)" >&2
  else
    fail "$*"
  fi
}
GRADE_OK=1
# Host tag is decided once, in the parent shell, before any
# check-only exit: hash pins are linux-x86_64 values, so any other
# host is never release-grade. Deciding it here (not inside a
# command substitution, where GRADE_OK=0 would be lost with the
# subshell) is what makes the downgrade stick.
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)  HOST_TAG="linux-x86_64" ;;
  Darwin-x86_64) HOST_TAG="darwin-x86_64" ;;
  Darwin-arm64)  HOST_TAG="darwin-arm64" ;;
  *)             HOST_TAG="unsupported" ;;
esac
if [ "$HOST_TAG" != linux-x86_64 ]; then
  GRADE_OK=0
  echo "note: host $(uname -s)-$(uname -m) is not linux-x86_64; toolchain hash pins are linux-x86_64 values, so this run is not release-grade" >&2
fi
# Result is returned in the global CHECKED_SHA256, never on
# stdout: callers must not use $(check_binary_hash ...), because
# the command substitution would run the GRADE_OK=0 downgrades
# above in a subshell and silently lose them.
CHECKED_SHA256=""
check_binary_hash() { # name path expected -> CHECKED_SHA256
  CHECKED_SHA256="$(sha256_of "$2")"
  echo "toolchain binary: $1 sha256 $CHECKED_SHA256" >&2
  if [ "$3" = none ]; then
    echo "warning: $1 hash check skipped (expected=none); not release-grade" >&2
    GRADE_OK=0
  elif [ "$HOST_TAG" != linux-x86_64 ]; then
    echo "note: $1 hash recorded only; pinned values are linux-x86_64" >&2
    GRADE_OK=0
  elif [ "$CHECKED_SHA256" != "$3" ]; then
    GRADE_OK=0
    mismatch "$1 binary SHA-256 is $CHECKED_SHA256, expected $3 (toolchain changed? see header)"
  fi
}
# Host tools: hashed and recorded; a hash differing from the
# recorded observation (or a tool present where none was
# observed, or absent where one was) downgrades the grade
# instead of failing the build.
grade_tool_hash() { # name actual expected
  if [ "$2" != "$3" ]; then
    echo "note: $1 sha256 $2 differs from recorded observation $3; not release-grade" >&2
    GRADE_OK=0
  fi
}

# --- Parameter validation (records are line-based; no injection) -------
case "$VERSION" in
  nowhere[0-9]*) ;;
  *) fail "--version must look like nowhereN (digits): '$VERSION'" ;;
esac
case "${VERSION#nowhere}" in
  *[!0-9]*|'') fail "--version must look like nowhereN (digits): '$VERSION'" ;;
esac
case "$JOBS" in
  *[!0-9]*|'') fail "--jobs must be a positive integer: '$JOBS'" ;;
esac
[ "${#JOBS}" -le 3 ] || fail "--jobs out of range: $JOBS"
if [ "$JOBS" -lt 1 ] || [ "$JOBS" -gt 256 ]; then
  fail "--jobs out of range: $JOBS"
fi
case "$SOURCE_DATE_EPOCH" in
  *[!0-9]*|'') fail "SOURCE_DATE_EPOCH must be a non-negative integer: '$SOURCE_DATE_EPOCH'" ;;
esac
[ "${#SOURCE_DATE_EPOCH}" -le 10 ] \
  || fail "SOURCE_DATE_EPOCH out of zip timestamp range (315532800..4354819198): '$SOURCE_DATE_EPOCH'"
# Zip timestamps span 1980-01-01..2107-12-31; outside that the
# swapped entry's timestamp would clamp or wrap silently.
if [ "$SOURCE_DATE_EPOCH" -lt 315532800 ] || [ "$SOURCE_DATE_EPOCH" -gt 4354819198 ]; then
  fail "SOURCE_DATE_EPOCH out of zip timestamp range (315532800..4354819198): '$SOURCE_DATE_EPOCH'"
fi
is_lower_hex "$EXPECTED_CONCORD_COMMIT" 40 \
  || fail "--expected-concord-commit must be 40 lowercase hex: '$EXPECTED_CONCORD_COMMIT'"
for pin in "$EXPECTED_CLANG_SHA256" "$EXPECTED_LLD_SHA256" \
           "$EXPECTED_RUSTC_SHA256" "$EXPECTED_CARGO_SHA256" \
           "$EXPECTED_LLVM_AR_SHA256" "$EXPECTED_LLVM_RANLIB_SHA256" \
           "$EXPECTED_CLANG_WRAPPER_SHA256" \
           "$EXPECTED_CLANGXX_WRAPPER_SHA256" \
           "$EXPECTED_LIBCXX_STATIC_SHA256" "$EXPECTED_LIBCXXABI_SHA256" \
           "$EXPECTED_COMPILER_RT_SHA256" "$EXPECTED_LIBSTD_SHA256" \
           "$EXPECTED_CMAKE_SHA256" "$EXPECTED_NINJA_SHA256" \
           "$EXPECTED_PYTHON3_SHA256" "$EXPECTED_GIT_SHA256"; do
  [ "$pin" = none ] || is_lower_hex "$pin" 64 \
    || fail "expected toolchain SHA-256 must be 64 lowercase hex or 'none': '$pin'"
done
require_single_line "--concord-dir" "$CONCORD_DIR"
require_single_line "--ndk" "$NDK"

ALLOW_FLAGS=""
[ "$ALLOW_SOURCE_MISMATCH" = 1 ] && ALLOW_FLAGS="$ALLOW_FLAGS --allow-source-mismatch"
[ "$ALLOW_TOOLCHAIN_MISMATCH" = 1 ] && ALLOW_FLAGS="$ALLOW_FLAGS --allow-toolchain-mismatch"
[ "$ALLOW_CARGO_HOME_CONFIG" = 1 ] && ALLOW_FLAGS="$ALLOW_FLAGS --allow-cargo-home-config"
[ "$TSNET_RUNTIME_PIN" = 1 ] && ALLOW_FLAGS="$ALLOW_FLAGS --tsnet-runtime-pin"
ALLOW_FLAGS="${ALLOW_FLAGS# }"
if [ "$CHECK_SOURCE_ONLY" = 1 ] && [ -n "$ALLOW_FLAGS" ]; then
  echo "error: --check-source-only cannot be combined with $ALLOW_FLAGS;" >&2
  echo "       a check-only run must be a full-pin check or fail (exit 2)" >&2
  exit 2
fi
if [ -n "$NEUTRALIZED_ENV" ]; then
  echo "warning: ignoring inherited environment that could redirect the build: $NEUTRALIZED_ENV" >&2
fi
ENV_OVERRIDES="$(env_overrides_record NOWHERE_VERSION CONCORD_DIR \
  ANDROID_NDK_HOME JOBS EXPECTED_NDK_RELEASE EXPECTED_NDK_REVISION \
  TSNET_SHA256 EXPECTED_CONCORD_COMMIT PATCH_FILE EXPECTED_CLANG_SHA256 \
  EXPECTED_LLD_SHA256 EXPECTED_RUSTC_SHA256 EXPECTED_CARGO_SHA256 \
  EXPECTED_LLVM_AR_SHA256 EXPECTED_LLVM_RANLIB_SHA256 \
  EXPECTED_CLANG_WRAPPER_SHA256 EXPECTED_CLANGXX_WRAPPER_SHA256 \
  EXPECTED_LIBCXX_STATIC_SHA256 EXPECTED_LIBCXXABI_SHA256 \
  EXPECTED_COMPILER_RT_SHA256 EXPECTED_LIBSTD_SHA256 \
  EXPECTED_CMAKE_SHA256 EXPECTED_NINJA_SHA256 EXPECTED_PYTHON3_SHA256 \
  EXPECTED_GIT_SHA256 SOURCE_DATE_EPOCH CARGO_HOME RUSTUP_HOME)"
PATH_SHA256="$(printf '%s' "$PATH" | sha256_stdin)"
# Resolve and hash python3/git before they execute the source
# check; the check itself is told the absolute git path.
SOURCE_CHECK_PYTHON3="$(tool_path python3)"
[ -n "$SOURCE_CHECK_PYTHON3" ] || fail "python3 not on PATH (used for the tree-matches-patch check)"
SOURCE_CHECK_GIT="$(tool_path git)"
[ -n "$SOURCE_CHECK_GIT" ] || fail "git not on PATH (used for the source-identity check)"
export SOURCE_CHECK_PYTHON3 SOURCE_CHECK_GIT
PYTHON3_SHA256="$(sha256_of "$SOURCE_CHECK_PYTHON3")"
GIT_SHA256="$(sha256_of "$SOURCE_CHECK_GIT")"
grade_tool_hash python3 "$PYTHON3_SHA256" "$EXPECTED_PYTHON3_SHA256"
grade_tool_hash git "$GIT_SHA256" "$EXPECTED_GIT_SHA256"
# Script identity: which exact scripts produced this record
# (a tag's scripts and main's scripts once diverged silently).
BUILD_SCRIPT_SHA256="$(sha256_of "$SCRIPT_DIR/build-libconcord.sh")"
if [ -f "$SCRIPT_DIR/swap-and-sign.sh" ]; then
  SWAP_SCRIPT_SHA256="$(sha256_of "$SCRIPT_DIR/swap-and-sign.sh")"
else
  SWAP_SCRIPT_SHA256="none"
fi
if [ -f "$ROOT_DIR/.github/workflows/ci.yml" ]; then
  CI_YML_SHA256="$(sha256_of "$ROOT_DIR/.github/workflows/ci.yml")"
else
  CI_YML_SHA256="none"
fi

[ -d "$CONCORD_DIR/crates" ] || fail "Concord tree not found: $CONCORD_DIR (use --concord-dir)"
CONCORD_DIR="$(cd "$CONCORD_DIR" && pwd -P)"

is_lower_hex "$TSNET_SHA256" 64 \
  || fail "--tsnet-sha256 must be 64 lowercase hex characters: '$TSNET_SHA256'"
if [ "$TSNET_RUNTIME_PIN" = 1 ] && [ -z "$TSNET_SHA256" ]; then
  fail "--tsnet-runtime-pin requires a --tsnet-sha256 value"
fi

# --- Source identity: baseline commit + patch applied ---------------------
[ -n "$PATCH_FILE" ] || PATCH_FILE="$ROOT_DIR/nowhere-concord-097.patch"
case "$PATCH_FILE" in
  \~/*) PATCH_FILE="$HOME/${PATCH_FILE#\~/}" ;;
  /*) ;;
  *) PATCH_FILE="$PWD/$PATCH_FILE" ;;
esac
require_single_line "--patch-file" "$PATCH_FILE"
# Pin-overrides: every pin-class value that differs from its
# built-in default, however it was set (env or flag). Any entry
# forces release-grade: no; recording the override without
# downgrading the grade was the old, contradictory behaviour.
PIN_OVERRIDES=""
pin_override_if_diff() { # name actual default
  if [ "$2" != "$3" ]; then
    PIN_OVERRIDES="${PIN_OVERRIDES:+$PIN_OVERRIDES }$1"
  fi
}
pin_override_if_diff EXPECTED_CONCORD_COMMIT \
  "$EXPECTED_CONCORD_COMMIT" "$DEFAULT_CONCORD_COMMIT"
pin_override_if_diff PATCH_FILE \
  "$(canonical_path "$PATCH_FILE")" \
  "$(canonical_path "$ROOT_DIR/nowhere-concord-097.patch")"
pin_override_if_diff TSNET_SHA256 "$TSNET_SHA256" "$DEFAULT_TSNET_SHA256"
pin_override_if_diff CONCORD_DIR \
  "$(canonical_path "$CONCORD_DIR")" \
  "$(canonical_path "$ROOT_DIR/concord-097")"
pin_override_if_diff ANDROID_NDK_HOME \
  "$(canonical_path "$NDK")" \
  "$(canonical_path "$SCRIPT_DIR/toolchain/android-ndk-r28c")"
pin_override_if_diff EXPECTED_NDK_RELEASE \
  "$EXPECTED_NDK_RELEASE" "$DEFAULT_NDK_RELEASE"
pin_override_if_diff EXPECTED_NDK_REVISION \
  "$EXPECTED_NDK_REVISION" "$DEFAULT_NDK_REVISION"
pin_override_if_diff SOURCE_DATE_EPOCH \
  "$SOURCE_DATE_EPOCH" "$DEFAULT_SOURCE_DATE_EPOCH"
for pin_name in EXPECTED_CLANG_SHA256 EXPECTED_LLD_SHA256 \
    EXPECTED_RUSTC_SHA256 EXPECTED_CARGO_SHA256 \
    EXPECTED_LLVM_AR_SHA256 EXPECTED_LLVM_RANLIB_SHA256 \
    EXPECTED_CLANG_WRAPPER_SHA256 EXPECTED_CLANGXX_WRAPPER_SHA256 \
    EXPECTED_LIBCXX_STATIC_SHA256 EXPECTED_LIBCXXABI_SHA256 \
    EXPECTED_COMPILER_RT_SHA256 EXPECTED_LIBSTD_SHA256 \
    EXPECTED_CMAKE_SHA256 EXPECTED_NINJA_SHA256 \
    EXPECTED_PYTHON3_SHA256 EXPECTED_GIT_SHA256; do
  default_name="DEFAULT_${pin_name#EXPECTED_}"
  pin_override_if_diff "$pin_name" "${!pin_name}" "${!default_name}"
done
[ -z "${CARGO_HOME:-}" ] || PIN_OVERRIDES="${PIN_OVERRIDES:+$PIN_OVERRIDES }CARGO_HOME"
[ -z "${RUSTUP_HOME:-}" ] || PIN_OVERRIDES="${PIN_OVERRIDES:+$PIN_OVERRIDES }RUSTUP_HOME"
if [ -n "$PIN_OVERRIDES" ]; then
  echo "note: pin-overrides past the built-in defaults: $PIN_OVERRIDES (release-grade: no)" >&2
fi
PATCH_SHA256=""
concord_head="unknown"
if [ -f "$PATCH_FILE" ]; then
  PATCH_SHA256="$(sha256_of "$PATCH_FILE")"
  # Tree-vs-patch first: it inspects .git/config and .git/info/*
  # from the filesystem before any git invocation can act on them.
  if [ -e "$CONCORD_DIR/.git" ]; then
    # --check-source-only does not check the cargo-home config
    # (stated in its output), so the ancestor check must not
    # fail on it either, whatever the tree layout; a real build
    # enforces it below.
    allow_cargo_home_check="$ALLOW_CARGO_HOME_CONFIG"
    [ "$CHECK_SOURCE_ONLY" = 1 ] && allow_cargo_home_check=1
    SOURCE_CHECK_ALLOW_CARGO_HOME_CONFIG="$allow_cargo_home_check" \
      verify_tree_matches_patch "$CONCORD_DIR" "$PATCH_FILE" \
      || source_mismatch "Concord tree is not exactly baseline + patch (see above; commit or remove the extra changes, or regenerate the patch)"
  fi
  if git -C "$CONCORD_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    concord_head="$(git -C "$CONCORD_DIR" rev-parse HEAD)"
    [ "$concord_head" = "$EXPECTED_CONCORD_COMMIT" ] \
      || source_mismatch "Concord HEAD is $concord_head, expected $EXPECTED_CONCORD_COMMIT (wrong baseline? see --expected-concord-commit)"
    echo "source: Concord HEAD $concord_head"
  else
    source_mismatch "Concord tree at $CONCORD_DIR is not a git checkout; cannot verify baseline commit $EXPECTED_CONCORD_COMMIT"
  fi
  if git -C "$CONCORD_DIR" apply --reverse --check "$PATCH_FILE" 2>/dev/null; then
    echo "source: patch $(basename "$PATCH_FILE") applied exactly (sha256 $PATCH_SHA256)"
  else
    source_mismatch "patch $PATCH_FILE is not applied exactly to $CONCORD_DIR (reverse-check failed; tree differs from the published patch)"
  fi
else
  # No marker-file downgrade: without the patch there is nothing to
  # reverse-check and no path set to compare, so the tree identity
  # is unverifiable. --allow-source-mismatch still only warns, and
  # the build record then says release-grade: no.
  source_mismatch "patch file not found: $PATCH_FILE (cannot verify the tree is baseline + patch; refusing to build an unverified tree)"
  echo "warning: continuing without patch verification (--allow-source-mismatch)" >&2
fi

if [ "$CHECK_SOURCE_ONLY" = 1 ]; then
  if [ -n "$PIN_OVERRIDES" ]; then
    echo "source checks passed for $VERSION (NOT full-pin: pin-overrides: $PIN_OVERRIDES; a build would be release-grade: no)"
  elif [ "$GRADE_OK" != 1 ]; then
    echo "source checks passed for $VERSION (source pins at built-in defaults, no --allow-*; but NOT release-grade: a host/tool downgrade already applies, see above)"
  else
    echo "source checks passed for $VERSION (source pins at built-in defaults, no --allow-*; release-grade itself is not determined by a check-only run)"
  fi
  echo "not checked by --check-source-only: NDK/Rust toolchain, cargo-home config, the build itself"
  exit 0
fi
[ -d "$NDK/toolchains/llvm/prebuilt" ] || fail "NDK not found: $NDK (use --ndk or ANDROID_NDK_HOME)"
NDK="$(cd "$NDK" && pwd)"

# --- NDK pin -------------------------------------------------------------
if [ -f "$NDK/source.properties" ]; then
  ndk_release="$(sed -n 's/^Pkg\.ReleaseName *= *//p' "$NDK/source.properties" | tr -d '\r')"
  ndk_revision="$(sed -n 's/^Pkg\.Revision *= *//p' "$NDK/source.properties" | tr -d '\r')"
  [ "$ndk_release" = "$EXPECTED_NDK_RELEASE" ] \
    || mismatch "NDK release is '${ndk_release:-unknown}', expected $EXPECTED_NDK_RELEASE"
  [ "$ndk_revision" = "$EXPECTED_NDK_REVISION" ] \
    || mismatch "NDK revision is '${ndk_revision:-unknown}', expected $EXPECTED_NDK_REVISION"
else
  mismatch "no source.properties in NDK at $NDK; cannot verify r28c pin"
fi

[ "$HOST_TAG" != unsupported ] \
  || fail "unsupported build host: $(uname -s)-$(uname -m)"
NDKBIN="$NDK/toolchains/llvm/prebuilt/$HOST_TAG/bin"
[ -x "$NDKBIN/aarch64-linux-android24-clang" ] \
  || fail "NDK clang for $HOST_TAG not found under $NDKBIN"

# --- Rust pin ------------------------------------------------------------
export PATH="$HOME/.cargo/bin:$PATH"
command -v cargo >/dev/null || fail "cargo not on PATH (install rustup)"
pinned_rust="$(sed -n 's/^channel *= *"\([^"]*\)".*/\1/p' "$CONCORD_DIR/rust-toolchain.toml" | head -1)"
[ -n "$pinned_rust" ] || fail "no channel pin in $CONCORD_DIR/rust-toolchain.toml"
# rustup resolves the toolchain from the tree's rust-toolchain.toml.
actual_rust="$(cd "$CONCORD_DIR" && rustc --version | awk '{print $2}')"
[ "$actual_rust" = "$pinned_rust" ] \
  || mismatch "rustc inside Concord tree is $actual_rust, rust-toolchain.toml pins $pinned_rust"
echo "toolchain: NDK ${ndk_release:-?} (${ndk_revision:-?}), rustc $actual_rust (pin $pinned_rust), version $VERSION"
check_binary_hash clang "$NDKBIN/clang" "$EXPECTED_CLANG_SHA256"; CLANG_SHA256="$CHECKED_SHA256"
check_binary_hash ld.lld "$NDKBIN/ld.lld" "$EXPECTED_LLD_SHA256"; LLD_SHA256="$CHECKED_SHA256"
check_binary_hash llvm-ar "$NDKBIN/llvm-ar" "$EXPECTED_LLVM_AR_SHA256"; LLVM_AR_SHA256="$CHECKED_SHA256"
check_binary_hash llvm-ranlib "$NDKBIN/llvm-ranlib" "$EXPECTED_LLVM_RANLIB_SHA256"; LLVM_RANLIB_SHA256="$CHECKED_SHA256"
check_binary_hash aarch64-linux-android24-clang "$NDKBIN/aarch64-linux-android24-clang" "$EXPECTED_CLANG_WRAPPER_SHA256"; CLANG_WRAPPER_SHA256="$CHECKED_SHA256"
check_binary_hash aarch64-linux-android24-clang++ "$NDKBIN/aarch64-linux-android24-clang++" "$EXPECTED_CLANGXX_WRAPPER_SHA256"; CLANGXX_WRAPPER_SHA256="$CHECKED_SHA256"
NDK_SYSROOT_LIB="$NDK/toolchains/llvm/prebuilt/$HOST_TAG/sysroot/usr/lib/aarch64-linux-android"
check_binary_hash libc++_static.a "$NDK_SYSROOT_LIB/libc++_static.a" "$EXPECTED_LIBCXX_STATIC_SHA256"; LIBCXX_STATIC_SHA256="$CHECKED_SHA256"
check_binary_hash libc++abi.a "$NDK_SYSROOT_LIB/libc++abi.a" "$EXPECTED_LIBCXXABI_SHA256"; LIBCXXABI_SHA256="$CHECKED_SHA256"
compiler_rt=""
for candidate in "$NDK"/toolchains/llvm/prebuilt/"$HOST_TAG"/lib/clang/*/lib/linux/libclang_rt.builtins-aarch64-android.a; do
  [ -f "$candidate" ] && compiler_rt="$candidate" && break
done
if [ -z "$compiler_rt" ]; then
  GRADE_OK=0
  mismatch "compiler-rt builtins archive not found under $NDK"
fi
COMPILER_RT_SHA256="none"
if [ -n "$compiler_rt" ]; then
  check_binary_hash libclang_rt.builtins-aarch64-android.a "$compiler_rt" "$EXPECTED_COMPILER_RT_SHA256"; COMPILER_RT_SHA256="$CHECKED_SHA256"
fi
rustc_bin="$(cd "$CONCORD_DIR" && rustup which rustc 2>/dev/null)" || rustc_bin="$(tool_path rustc)"
cargo_bin="$(cd "$CONCORD_DIR" && rustup which cargo 2>/dev/null)" || cargo_bin="$(tool_path cargo)"
check_binary_hash rustc "$rustc_bin" "$EXPECTED_RUSTC_SHA256"; RUSTC_SHA256="$CHECKED_SHA256"
check_binary_hash cargo "$cargo_bin" "$EXPECTED_CARGO_SHA256"; CARGO_SHA256="$CHECKED_SHA256"
rust_sysroot="$(cd "$CONCORD_DIR" && rustc --print sysroot)"
libstd_count=0
libstd_path=""
for candidate in "$rust_sysroot"/lib/rustlib/aarch64-linux-android/lib/libstd-*.rlib; do
  if [ -f "$candidate" ]; then
    libstd_count=$((libstd_count + 1))
    libstd_path="$candidate"
  fi
done
LIBSTD_SHA256="none"
if [ "$libstd_count" = 1 ]; then
  check_binary_hash libstd.rlib "$libstd_path" "$EXPECTED_LIBSTD_SHA256"; LIBSTD_SHA256="$CHECKED_SHA256"
else
  GRADE_OK=0
  mismatch "expected exactly one aarch64-linux-android libstd rlib under $rust_sysroot, found $libstd_count"
fi
echo "tsnet packaging pin: $TSNET_SHA256 (verified by swap-and-sign.sh; no runtime pin on Android)"

# Inherited rustflags/wrappers were unset at the top of the script;
# the flags set below are the whole set. A cargo config in
# $CARGO_HOME can still redirect sources or the linker, so its
# presence fails the build unless explicitly allowed (and then its
# hash and the allow flag are recorded, release-grade: no).
CARGO_HOME_CONFIG_SHA256="none"
for cargo_config in "${CARGO_HOME:-$HOME/.cargo}/config.toml" "${CARGO_HOME:-$HOME/.cargo}/config"; do
  if [ -f "$cargo_config" ]; then
    CARGO_HOME_CONFIG_SHA256="$(sha256_of "$cargo_config")"
    if [ "$ALLOW_CARGO_HOME_CONFIG" = 1 ]; then
      echo "warning: $cargo_config exists and can redirect the build; allowed by --allow-cargo-home-config, sha256 recorded" >&2
    else
      fail "$cargo_config exists and can redirect the build (sources/linker); remove it or pass --allow-cargo-home-config (recorded, not release-grade)"
    fi
    break
  fi
done
# Host tools: recorded, and a hash differing from the recorded
# observation downgrades the grade (python3/git were already
# hashed before the source check; cmake/ninja join them here).
record_tool_hash() { # path-or-empty
  if [ -n "$1" ] && [ -f "$1" ]; then sha256_of "$1"; else echo none; fi
}
CMAKE_BIN="$(tool_path cmake)"
NINJA_BIN="$(tool_path ninja)"
CMAKE_SHA256="$(record_tool_hash "$CMAKE_BIN")"
NINJA_SHA256="$(record_tool_hash "$NINJA_BIN")"
grade_tool_hash cmake "$CMAKE_SHA256" "$EXPECTED_CMAKE_SHA256"
grade_tool_hash ninja "$NINJA_SHA256" "$EXPECTED_NINJA_SHA256"
CMAKE_TOOLCHAIN_SHA256="$(record_tool_hash "$SCRIPT_DIR/android.toolchain.cmake")"

# --- Build environment (same variables FlClash's cargoCore / Concord CI set)
export ANDROID_NDK_HOME="$NDK" ANDROID_NDK_ROOT="$NDK" NDK_HOME="$NDK"
export PATH="$NDKBIN:$PATH"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$NDKBIN/aarch64-linux-android24-clang"
export CC_aarch64_linux_android="$NDKBIN/aarch64-linux-android24-clang"
export CXX_aarch64_linux_android="$NDKBIN/aarch64-linux-android24-clang++"
export AR_aarch64_linux_android="$NDKBIN/llvm-ar"
export RANLIB_aarch64_linux_android="$NDKBIN/llvm-ranlib"
export BORING_BSSL_RUST_CPPLIB="c++_static"
export CONCORD_PRODUCT_NAME="FlClash"
export CARGO_INCREMENTAL=0
export ZERO_AR_DATE=1

# Path remapping: keep build-machine absolute paths out of the library.
# Longest prefixes first. C/C++ (BoringSSL) gets the same treatment via
# -ffile-prefix-map; __FILE__ in vendored C sources is the usual leak.
# Paths with spaces: cargo splits *_RUSTFLAGS on plain whitespace and
# does not honour shell quoting, so quoted flags break the build (seen
# in testing). With no spaces, pass flags unquoted as before; with
# spaces, pass rustflags as a TOML array via --config (exact strings),
# and shell-quote CFLAGS/bindgen args (cc/bindgen split shell-style).
qflag() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
# -Wl,-z,max-page-size=16384: pin 16 KiB LOAD alignment explicitly
# instead of relying on the NDK r28 default, so a future toolchain
# default change cannot silently produce a 4 KiB-aligned library
# that fails to load on 16 KiB-page kernels. swap-and-sign.sh
# asserts every LOAD alignment >= 0x4000 before signing.
REMAP_FLAGS=(
  "-C" "link-arg=-Wl,-z,max-page-size=16384"
  "--remap-path-prefix=$CONCORD_DIR=concord"
  "--remap-path-prefix=$ROOT_DIR=."
  "--remap-path-prefix=$HOME/.cargo=.cargo"
  "--remap-path-prefix=$HOME/.rustup=.rustup"
  "--remap-path-prefix=$NDK=.ndk"
  "--remap-path-prefix=$HOME=~"
)
CARGO_CONFIG_ARGS=()
case "$CONCORD_DIR$ROOT_DIR$NDK$HOME" in
  *" "*)
    toml_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
    rustflags_toml=""
    for flag in "${REMAP_FLAGS[@]}"; do
      rustflags_toml="$rustflags_toml\"$(toml_escape "$flag")\","
    done
    CARGO_CONFIG_ARGS=(--config "target.aarch64-linux-android.rustflags=[${rustflags_toml%,}]")
    unset CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS
    echo "note: build path contains spaces; rustflags passed via --config" >&2
    ;;
  *)
    export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="${REMAP_FLAGS[*]}"
    ;;
esac
# Only quote when a path actually contains spaces: with plain paths the
# unquoted form is the proven one, and a splitter that does not strip
# quotes would pass them through to clang literally.
case "$CONCORD_DIR$NDK$HOME" in
  *" "*)
    CFLAGS_aarch64_linux_android="-DNDEBUG $(qflag "-ffile-prefix-map=$CONCORD_DIR=concord") $(qflag "-ffile-prefix-map=$HOME/.cargo=.cargo") $(qflag "-ffile-prefix-map=$NDK=.ndk") $(qflag "-ffile-prefix-map=$HOME=~")"
    export CFLAGS_aarch64_linux_android
    ;;
  *)
    export CFLAGS_aarch64_linux_android="-DNDEBUG -ffile-prefix-map=$CONCORD_DIR=concord -ffile-prefix-map=$HOME/.cargo=.cargo -ffile-prefix-map=$NDK=.ndk -ffile-prefix-map=$HOME=~"
    ;;
esac
export CXXFLAGS_aarch64_linux_android="$CFLAGS_aarch64_linux_android"

# CMake toolchain file shipped next to this script; it reads
# $ENV{ANDROID_NDK_HOME}, so nothing machine-specific is written into the
# repository (the old script overwrote it with an absolute NDK path).
export CMAKE_TOOLCHAIN_FILE_aarch64_linux_android="$SCRIPT_DIR/android.toolchain.cmake"
[ -f "$CMAKE_TOOLCHAIN_FILE_aarch64_linux_android" ] \
  || fail "missing $CMAKE_TOOLCHAIN_FILE_aarch64_linux_android"
case "$NDK" in
  *" "*)
    BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android="$(qflag "--sysroot=$NDK/toolchains/llvm/prebuilt/$HOST_TAG/sysroot") --target=aarch64-linux-android24"
    export BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android
    ;;
  *) export BINDGEN_EXTRA_CLANG_ARGS_aarch64_linux_android="--sysroot=$NDK/toolchains/llvm/prebuilt/$HOST_TAG/sysroot --target=aarch64-linux-android24" ;;
esac

if [ "$TSNET_RUNTIME_PIN" = 1 ]; then
  echo "warning: --tsnet-runtime-pin exports CONCORD_TSNET_SHA256; on Android this" >&2
  echo "         breaks loading the APK-bundled tsnet library (see header)." >&2
  export CONCORD_TSNET_SHA256="$TSNET_SHA256"
else
  # Make sure a stray caller value cannot silently become a runtime pin.
  unset CONCORD_TSNET_SHA256 CONCORD_TSNET_REQUIRED CONCORD_DIST_RELEASE
fi

cd "$CONCORD_DIR"
# Fresh isolated target dir: a pre-seeded target/ (ignored by git,
# outside the source check) must never supply build artifacts or a
# cmake cache to a release build. The library and its record are
# installed atomically to the canonical path afterwards, so
# swap-and-sign.sh's default --lib path is unchanged.
BUILD_TARGET_DIR="$(mktemp -d "$CONCORD_DIR/target-build.XXXXXXXX")"
trap 'rm -rf "$BUILD_TARGET_DIR"' EXIT
export CARGO_TARGET_DIR="$BUILD_TARGET_DIR"
time cargo build --release --locked -j "$JOBS" "${CARGO_CONFIG_ARGS[@]}" -p concord-android --target aarch64-linux-android

BUILT_LIB="$BUILD_TARGET_DIR/aarch64-linux-android/release/libconcord.so"
[ -f "$BUILT_LIB" ] || fail "build finished but $BUILT_LIB is missing"
LIB="$CONCORD_DIR/target/aarch64-linux-android/release/libconcord.so"
mkdir -p "$(dirname "$LIB")"
lib_sha="$(sha256_of "$BUILT_LIB")"
echo "$lib_sha  $LIB"
# Build record: swap-and-sign.sh refuses to sign a library whose hash,
# baseline commit, patch hash, version, or tsnet pin does not match
# this record, and refuses a release-grade: no record unless
# --allow-unpinned. Keep it next to the library. The record is
# published before the library: a crash between the two leaves a
# record describing a library that is not there (swap fails
# closed), never a new library paired with a stale record that
# happens to match an older build.
BUILD_RECORD="${LIB%.so}.build.txt"
BUILD_RECORD_TMP="$(mktemp "$(dirname "$BUILD_RECORD")/.build-record.XXXXXXXX")"
RELEASE_GRADE=yes
[ -n "$ALLOW_FLAGS" ] && RELEASE_GRADE=no
[ -n "$PIN_OVERRIDES" ] && RELEASE_GRADE=no
[ "$GRADE_OK" = 1 ] || RELEASE_GRADE=no
[ "$CARGO_HOME_CONFIG_SHA256" = none ] || RELEASE_GRADE=no
{
  echo "flclash-nowhere build record"
  echo "version: $VERSION"
  echo "libconcord-sha256: $lib_sha"
  echo "concord-commit: $concord_head"
  echo "patch-file: $(basename "$PATCH_FILE")"
  echo "patch-sha256: ${PATCH_SHA256:-none}"
  echo "libconcord-tsnet-sha256: $TSNET_SHA256"
  echo "ndk-release: ${ndk_release:-unknown}"
  echo "ndk-revision: ${ndk_revision:-unknown}"
  echo "rustc-version: $actual_rust"
  echo "clang-sha256: $CLANG_SHA256"
  echo "ld.lld-sha256: $LLD_SHA256"
  echo "rustc-sha256: $RUSTC_SHA256"
  echo "cargo-sha256: $CARGO_SHA256"
  echo "cargo-home-config-sha256: $CARGO_HOME_CONFIG_SHA256"
  echo "llvm-ar-sha256: $LLVM_AR_SHA256"
  echo "llvm-ranlib-sha256: $LLVM_RANLIB_SHA256"
  echo "clang-wrapper-sha256: $CLANG_WRAPPER_SHA256"
  echo "clangxx-wrapper-sha256: $CLANGXX_WRAPPER_SHA256"
  echo "libc++-static-sha256: $LIBCXX_STATIC_SHA256"
  echo "libc++abi-sha256: $LIBCXXABI_SHA256"
  echo "compiler-rt-sha256: $COMPILER_RT_SHA256"
  echo "libstd-sha256: $LIBSTD_SHA256"
  echo "cmake-sha256: $CMAKE_SHA256"
  echo "ninja-sha256: $NINJA_SHA256"
  echo "python3-sha256: $PYTHON3_SHA256"
  echo "git-sha256: $GIT_SHA256"
  echo "android-toolchain-cmake-sha256: $CMAKE_TOOLCHAIN_SHA256"
  echo "build-script-sha256: $BUILD_SCRIPT_SHA256"
  echo "swap-script-sha256: $SWAP_SCRIPT_SHA256"
  echo "ci-yml-sha256: $CI_YML_SHA256"
  echo "build-host: $(uname -s)-$(uname -m)"
  echo "allow-flags: ${ALLOW_FLAGS:-none}"
  echo "pin-overrides: ${PIN_OVERRIDES:-none}"
  echo "env-overrides: $ENV_OVERRIDES"
  echo "neutralized-env: ${NEUTRALIZED_ENV:-none}"
  echo "path-sha256: $PATH_SHA256"
  echo "release-grade: $RELEASE_GRADE"
  echo "source-date-epoch: $SOURCE_DATE_EPOCH"
} > "$BUILD_RECORD_TMP"
chmod 644 "$BUILD_RECORD_TMP"
fsync_path "$BUILD_RECORD_TMP"
publish_staged "$BUILD_RECORD_TMP" "$BUILD_RECORD" 1
atomic_copy "$BUILT_LIB" "$LIB"
ls -l "$LIB"
cat "$BUILD_RECORD"
echo "built libconcord.so for $VERSION (SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH)"
