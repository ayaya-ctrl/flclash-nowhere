#!/bin/bash
# Swap libconcord.so in the official FlClash arm64 APK, zipalign, re-sign.
#
# Defaults reproduce the nowhere15 release package in this repository's
# layout. Keep the keystore and its password outside the repository
# (the default keystore path is ~/.config/flclash-nowhere/, with the
# legacy in-tree packaging/flclash-nowhere.keystore only as a warned,
# not-release-grade fallback; the keystore must be owner-only and
# owned by the invoking user) and the password in a
# 600-permission file -- the script refuses a group/other-readable
# or foreign-owned password file -- never on the
# command line or in shell history:
#   KEYSTORE_PASSWORD_FILE=$HOME/.config/flclash-nowhere/keystore-password \
#     bash packaging/swap-and-sign.sh
# (invoked via bash explicitly: the publish channel does not
# preserve git file modes, so the scripts land as 100644)
# The signer certificate fingerprint is asserted by default against
# the published value below; --expected-cert-sha256 overrides it for
# a rebuild with a different key (recorded, not release-grade), and
# an empty value is an error, so forgetting the flag can no longer
# silently sign with the wrong key.
# Everything is parameterised for the next rebase; see --help.
#
# What is asserted (any failure aborts, nothing is signed):
#   * official APK SHA-256 equals the pinned 0.9.7 release digest;
#   * the official libconcord_tsnet.so inside it equals its pinned SHA-256
#     (the tsnet library is kept byte-for-byte; upgrade checklist below);
#   * the new libconcord.so is ELF64 little-endian AArch64 DYN with
#     LOAD alignment >= 0x4000 (16 KiB pages), a GNU_RELRO segment,
#     a non-executable GNU_STACK, no TEXTREL, BIND_NOW, no
#     DT_RUNPATH/DT_RPATH (they would
#     redirect NEEDED resolution), a SONAME identical to the
#     official library's (both absent for 0.9.7), defined dynamic
#     exports of every symbol type (FUNC/OBJECT/IFUNC/COMMON,
#     Bind GLOBAL/WEAK and Vis not HIDDEN) covering the official
#     export set (extra exports are warned
#     about and counted in the release record), and NEEDED entries
#     that are system libraries only;
#   * badging: package, versionName, versionCode, minSdk and
#     native-code, matched exactly (native-code must be exactly
#     'arm64-v8a', not a list containing it);
#   * after signing: exactly one signer, v2+v3 schemes verified and
#     v1/v3.1/v4 absent (no .idsig sidecar), certificate
#     fingerprint as above, zipalign -c -P 16 passes; the entry list and
#     entry order match the official APK and every entry except
#     lib/arm64-v8a/libconcord.so is byte-identical (per-entry
#     SHA-256 of the decompressed contents, not just CRC) with
#     identical compression type, external/internal attributes,
#     timestamps, extra fields, comments and flag bits; the
#     swapped entry keeps the official compression type and 0644
#     attributes (its timestamp is SOURCE_DATE_EPOCH by design);
#   * the library being signed is the one the build produced: its
#     SHA-256 must match the build record build-libconcord.sh wrote
#     next to it (libconcord.build.txt), an explicit
#     --expected-lib-sha256, or a release record passed with
#     --release-record-in, and both records' version must equal
#     the --version being signed (a record with no version, or
#     --expected-lib-sha256 with no record at all so no version can
#     be checked, fails). A build record that says release-grade: no
#     (the build used an --allow-* or a cargo-home config) is refused
#     unless --allow-unpinned. This catches signing a stale or wrong
#     library by accident; it is not provenance. The build record is
#     unsigned plain text, so anyone who can write the record (and
#     holds the keystore) can sign an arbitrary .so -- the checks
#     make that a deliberate act, not an accident, and
#     --allow-unpinned downgrades them to warnings for experiments.
#     The record must also be internally consistent to be taken at
#     release-grade: yes: no duplicated keys anywhere in it (one
#     ^[^:[:space:]]+: grammar for reader and duplicate check
#     alike), allow-flags and pin-overrides both none, no
#     cargo-home config, env-overrides entries all known names
#     with pin values equal to the built-in defaults (path pins
#     compared canonically, empty meaning the default, a set
#     CARGO_HOME/RUSTUP_HOME contradicting grade yes), and every
#     grade-yes field present with its pinned value (concord
#     commit, patch and tsnet hashes, source-date-epoch, and for
#     a build record the toolchain hashes incl. cmake/ninja and
#     the android toolchain cmake file, build-host Linux-x86_64;
#     for a release record build-release-grade, force,
#     password sources, official/cert hashes and a non-legacy
#     keystore location); an inconsistent record is treated as
#     release-grade: no. A --release-record-in record is held to
#     the same standard: grade no is refused unless
#     --allow-unpinned, exactly like the build record. The
#     release record states allow-flags, pin-overrides,
#     env-overrides, neutralized-env, force, password-source, both
#     packaging scripts' SHA-256 and release-grade for the signing
#     run itself; release-grade is yes only when no pin was
#     overridden past its default (official/tsnet/cert/commit/
#     patch/toolchain/badging pins, input paths, a set
#     CARGO_HOME/JAVA_HOME), --force was not used, both passwords
#     came from files (ks/key sources recorded separately; either
#     one from the environment downgrades), the keystore is not
#     at the legacy in-tree location, the host is linux-x86_64,
#     host-tool hashes
#     match the recorded observations, and the build record's
#     script/python3/git hashes match this run's;
#   * the Concord tree is at the pinned baseline commit whose
#     worktree content is exactly baseline + integration patch
#     (every tracked file's blob hash and mode verified against a
#     temporary index, so hunk-outside edits and chmods fail) --
#     including ignored files anywhere in the tree (build-output
#     whitelist only), skip-worktree/assume-unchanged flags, replace
#     refs, grafts, .git/info/exclude, any .git/config key outside
#     an allowlist of clone/actions-checkout keys, a non-empty
#     objects/info/alternates and ancestor .cargo/config; a missing
#     patch file fails rather than downgrading to marker files --
#     and the tsnet pin recorded at build time agrees with
#     --expected-tsnet-sha256 here (the two pins cannot silently
#     contradict each other);
#   * toolchain binaries (zipalign/aapt2/apksigner wrapper and
#     apksigner.jar/llvm-readelf) match the recorded linux-x86_64
#     hashes (observed values, see build-libconcord.sh header for
#     what that does and does not prove); a missing apksigner.jar
#     fails rather than merely warning. java is asserted to major
#     21 and java/zip/unzip/python3/git hashes are recorded, a
#     mismatch downgrading the grade. PATH itself is recorded by
#     hash, not asserted: release-grade presumes a trusted PATH,
#     tools are hashed after resolution, and python3/git are
#     resolved and hashed before the source check they execute;
# Inherited environment that could inject code into java/python3/
# zip/git (JAVA_TOOL_OPTIONS, PYTHONPATH, ZIPOPT, GIT_DIR,
# LD_PRELOAD, ...) is unset before anything runs and the names
# present are recorded. The output APK and release record are never
# overwritten unless --force is given (a dangling symlink counts as
# existing; --force is recorded and is not release-grade; a
# directory as --out/--release-record is refused even with
# --force).
# Publishing stages both files as fsynced temp files in their
# target directories, then publishes the release record first and
# the APK second by hard link (which fails atomically if the
# destination appeared since the existence check, closing the
# check-then-publish TOCTOU; --force renames instead). A crash
# can therefore leave a record without an APK, never an APK
# without its record; if the APK link loses a race, the just-
# published record is rolled back.
#
# The keystore password reaches apksigner through its environment
# (env:), never its command line, and is passed to that one process
# only: it is captured, unset from this script's environment, and
# re-supplied solely on the apksigner invocation, so zip/python3/etc.
# do not inherit it. The key alias is "flclash-nowhere" by default
# (--alias / KEY_ALIAS).
#
# Reproducibility: SOURCE_DATE_EPOCH (default: zip epoch) fixes the swapped
# entry's timestamp, zip -X strips extra fields, and a release record with
# sizes/hashes is written next to the APK. The library entry stays deflate
# compressed like every official .so (extractNativeLibs=true); do not use
# zip -0/stored.
#
# Upgrade checklist (new FlClash/Concord baseline):
#   1. Update the official APK, its pinned SHA-256 (--expected-official-sha256)
#      and the expected badging values.
#   2. Recompute the tsnet pin from the new official APK and pass
#      --expected-tsnet-sha256; never reuse the old tsnet library with a new
#      core (C ABI has no version handshake beyond cts_abi_version, and the
#      core and tsnet must come from the same official release).
#   3. Rebuild libconcord.so from the matching Concord submodule commit.
#   4. Bump --version nowhereN and re-run; check the release record.
#   5. Update the published certificate fingerprint default below if
#      the signing key ever changes (and say so loudly in README).
set -euo pipefail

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

# Environment that could inject code into java (apksigner/aapt2),
# python3, zip/unzip or git, or redirect the checks. Unset before
# anything runs; names present are recorded, never values. The
# password variables are captured and unset separately below.
neutralize_env_prefixes
neutralize_env \
  GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE GIT_PREFIX \
  GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM \
  GIT_LITERAL_PATHSPECS GIT_PAGER GIT_EXTERNAL_DIFF GIT_SSH GIT_SSH_COMMAND \
  GIT_ASKPASS GIT_CONFIG GIT_CONFIG_COUNT \
  PYTHONPATH PYTHONHOME PYTHONSTARTUP PYTHONBREAKPOINT PYTHONINSPECT \
  PYTHONUSERBASE JAVA_TOOL_OPTIONS JDK_JAVA_OPTIONS _JAVA_OPTIONS \
  JAVA_OPTS GRADLE_OPTS CLASSPATH ZIPOPT UNZIP BASH_ENV ENV CDPATH \
  RUSTC_WRAPPER RUSTC_WORKSPACE_WRAPPER

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

VERSION="${NOWHERE_VERSION:-nowhere15}"
FLCLASH_VERSION="${FLCLASH_VERSION:-0.9.7}"
CONCORD_DIR="${CONCORD_DIR:-$ROOT_DIR/concord-097}"
OFFICIAL_APK_ENV="${OFFICIAL_APK:-}"
OFFICIAL_APK="${OFFICIAL_APK:-$SCRIPT_DIR/FlClash-$FLCLASH_VERSION-android-arm64.apk}"
LIB="${LIBCONCORD:-}"
OUT="${OUT_APK:-$SCRIPT_DIR/FlClash-$FLCLASH_VERSION-$VERSION-arm64.apk}"
# Keystore default lives outside the repository; the legacy in-tree
# path is only a warned fallback (see .gitignore for the other half
# of not committing it by accident).
if [ -n "${KEYSTORE_PATH:-}" ]; then
  KEYSTORE="$KEYSTORE_PATH"
  KEYSTORE_LOCATION="env"
elif [ -f "$HOME/.config/flclash-nowhere/flclash-nowhere.keystore" ]; then
  KEYSTORE="$HOME/.config/flclash-nowhere/flclash-nowhere.keystore"
  KEYSTORE_LOCATION="home-config"
else
  KEYSTORE="$SCRIPT_DIR/flclash-nowhere.keystore"
  KEYSTORE_LOCATION="in-tree-legacy"
fi
KEY_ALIAS="${KEY_ALIAS:-flclash-nowhere}"
NDK="${ANDROID_NDK_HOME:-$SCRIPT_DIR/toolchain/android-ndk-r28c}"
BUILD_TOOLS="${ANDROID_BUILD_TOOLS:-$SCRIPT_DIR/toolchain/android-16}"
# Built-in pin defaults: a final pin value differing from its
# default (env or flag) is a pin-override, release-grade: no.
# Output paths, the keystore path and the key alias are not pins
# (the certificate fingerprint is asserted instead).
DEFAULT_FLCLASH_VERSION="0.9.7"
DEFAULT_OFFICIAL_SHA256="691d481b8d6737070501470db54590cee123d3730170466b35f1615f61a8d5ce"
DEFAULT_TSNET_SHA256="8fc72e13664da287fad68747ccacec9e9f5a172776429c6edaa9ea623f6b9a24"
DEFAULT_CONCORD_COMMIT="75f4014f32e149732979cf167485820199263400"
DEFAULT_PACKAGE="com.follow.clash"
DEFAULT_VERSION_CODE="2026124018"
DEFAULT_MIN_SDK="24"
DEFAULT_SOURCE_DATE_EPOCH="315532800"
EXPECTED_OFFICIAL_SHA256="${EXPECTED_OFFICIAL_SHA256:-$DEFAULT_OFFICIAL_SHA256}"
EXPECTED_TSNET_SHA256="${EXPECTED_TSNET_SHA256:-$DEFAULT_TSNET_SHA256}"
PUBLISHED_CERT_SHA256="d514eea48cbe056ac2339b6558037f14e47df9f7f06eca15cdcabfcc81814b6a"
EXPECTED_CERT_SHA256="${EXPECTED_CERT_SHA256:-$PUBLISHED_CERT_SHA256}"
EXPECTED_PACKAGE="${EXPECTED_PACKAGE:-$DEFAULT_PACKAGE}"
EXPECTED_VERSION_CODE="${EXPECTED_VERSION_CODE:-$DEFAULT_VERSION_CODE}"
EXPECTED_MIN_SDK="${EXPECTED_MIN_SDK:-$DEFAULT_MIN_SDK}"
ALLOW_UNPINNED=0
CHECK_SOURCE_ONLY=0
ALLOW_TOOLCHAIN_MISMATCH=0
ALLOW_CARGO_HOME_CONFIG=0
FORCE=0
EXPECTED_LIB_SHA256="${EXPECTED_LIB_SHA256:-}"
RELEASE_RECORD_IN="${RELEASE_RECORD_IN:-}"
EXPECTED_CONCORD_COMMIT="${EXPECTED_CONCORD_COMMIT:-$DEFAULT_CONCORD_COMMIT}"
PATCH_FILE="${PATCH_FILE:-}"
# Observed linux-x86_64 toolchain binary hashes (see header).
DEFAULT_ZIPALIGN_SHA256="c5f559e946de5a9e7d58792181db20383b228877812136bc469d97ae00a43b0a"
EXPECTED_ZIPALIGN_SHA256="${EXPECTED_ZIPALIGN_SHA256:-$DEFAULT_ZIPALIGN_SHA256}"
DEFAULT_AAPT2_SHA256="1a6a396b9cd071f7040071fdd108718cb98c3c9f4960044f373b288993d19eb7"
EXPECTED_AAPT2_SHA256="${EXPECTED_AAPT2_SHA256:-$DEFAULT_AAPT2_SHA256}"
DEFAULT_APKSIGNER_JAR_SHA256="3716d9311e55d2b0918a2fd9d54ba9e406c5f6abeea700b287f11259bc163dec"
EXPECTED_APKSIGNER_JAR_SHA256="${EXPECTED_APKSIGNER_JAR_SHA256:-$DEFAULT_APKSIGNER_JAR_SHA256}"
DEFAULT_APKSIGNER_WRAPPER_SHA256="b47549e373b895ce6ca620d0c7887e674d9615ffa837a86ac601dcfd04adb0f0"
EXPECTED_APKSIGNER_WRAPPER_SHA256="${EXPECTED_APKSIGNER_WRAPPER_SHA256:-$DEFAULT_APKSIGNER_WRAPPER_SHA256}"
DEFAULT_READELF_SHA256="2a28d786027488ebd0e260efe59d15c5dedb939eacbae34a6a9065a3a2f6d054"
EXPECTED_READELF_SHA256="${EXPECTED_READELF_SHA256:-$DEFAULT_READELF_SHA256}"
# Host-tool observations: mismatch downgrades the grade, not fail.
DEFAULT_JAVA_SHA256="75fc4bd3b528a2058a94fa2249a620c73c0717d652e9a072be1e13ba2fcc10dc"
EXPECTED_JAVA_SHA256="${EXPECTED_JAVA_SHA256:-$DEFAULT_JAVA_SHA256}"
DEFAULT_ZIP_SHA256="7e79c60c3d1e182664a1bce9a70a13462e5da4a087ae5aa75950695ce7431b0a"
EXPECTED_ZIP_SHA256="${EXPECTED_ZIP_SHA256:-$DEFAULT_ZIP_SHA256}"
DEFAULT_UNZIP_SHA256="b582f2d782989a4d0105284b8032b076222eb29a6c141b5c53b792c864199396"
EXPECTED_UNZIP_SHA256="${EXPECTED_UNZIP_SHA256:-$DEFAULT_UNZIP_SHA256}"
DEFAULT_PYTHON3_SHA256="e50d468e8b0adfb05733f5b87b3cff34829c4a8c1aea50c865aa8bdfe4bb150f"
EXPECTED_PYTHON3_SHA256="${EXPECTED_PYTHON3_SHA256:-$DEFAULT_PYTHON3_SHA256}"
DEFAULT_GIT_SHA256="41040e9fffe9eefc91874180433f8bded8e0324a20bf76d8969c64eb2bd75c27"
EXPECTED_GIT_SHA256="${EXPECTED_GIT_SHA256:-$DEFAULT_GIT_SHA256}"
# Build-side toolchain pins, for cross-checking that a build
# record claiming release-grade: yes recorded the pinned values
# (same observations as build-libconcord.sh).
BUILD_PIN_CLANG_SHA256="6156dd4e5e466333197a00b8d20bca72c292186643b749dcaaa3aa9164afb1de"
BUILD_PIN_LLD_SHA256="0bb0398c038e4c8b5e01e61061f6d9349961fb495efb4cbf2552e36058acf0be"
BUILD_PIN_RUSTC_SHA256="5073422953727c9427a76b7fce03aa9404da46315e5a1e4965389512a41e8db0"
BUILD_PIN_CARGO_SHA256="84d55d77232a921da96bcf2e1f78532ef5c5221803aae4448d9e220d48ebd808"
BUILD_PIN_LLVM_AR_SHA256="fca4e66c591578b67dbd10e17e1112dc06fc02b202753bf91b4d2460083ab09e"
BUILD_PIN_LLVM_RANLIB_SHA256="fca4e66c591578b67dbd10e17e1112dc06fc02b202753bf91b4d2460083ab09e"
BUILD_PIN_CLANG_WRAPPER_SHA256="2c82f72dd2090b3f3a1ac2aa84644fd8ebe2afdb4a4bb8700e430766e1acc368"
BUILD_PIN_CLANGXX_WRAPPER_SHA256="cf489e3486ede2515e94dc69adc641daf2b0f8fd5abe8ad71f475dae5db52976"
BUILD_PIN_LIBCXX_STATIC_SHA256="111648eb99781b8a734f3557aa1bd1efbd875af6b35b545eae1d89d75cd41b2a"
BUILD_PIN_LIBCXXABI_SHA256="da34de171d83e7e9fb0d7b99ce9b0ac88ce5368dd3b581efe13971ef6152edbe"
BUILD_PIN_COMPILER_RT_SHA256="9c94855d5c2e6db3797dc4b45fc4122927bd508944ac8ca4f4519c68a58f2ab1"
BUILD_PIN_LIBSTD_SHA256="6859274834401c7d2e2c866a2deeb60bfd9c48d78175b4909f3f811d27b4eb91"
BUILD_PIN_NDK_RELEASE="r28c"
BUILD_PIN_NDK_REVISION="28.2.13676358"
BUILD_PIN_RUSTC_VERSION="1.100.0"
BUILD_PIN_CMAKE_SHA256="1c5227af4edd22d8d689def545e18ee458260c0fd579eba2187967f38817e638"
BUILD_PIN_NINJA_SHA256="none"
BUILD_PIN_ANDROID_TOOLCHAIN_CMAKE_SHA256="b3823c456de9b478e776ace475d275cc30cdc974c065b0a3574c3d64a37fe659"
RELEASE_RECORD="${RELEASE_RECORD:-}"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-315532800}"

usage() {
  cat <<'EOF'
Usage: swap-and-sign.sh [options]
  --version <nowhereN>        release label (default: nowhere15)
  --flclash-version <x.y.z>   official FlClash version (default: 0.9.7)
  --concord-dir <dir>         patched Concord tree (default: ../concord-097)
  --official-apk <path>       official arm64 APK (default: ./FlClash-0.9.7-android-arm64.apk)
  --lib <path>                built libconcord.so (default: <concord>/target/.../libconcord.so)
  --out <path>                output APK (default: ./FlClash-0.9.7-nowhere15-arm64.apk)
  --keystore <path>           signing keystore (default: ~/.config/flclash-nowhere/flclash-nowhere.keystore,
                              legacy ./flclash-nowhere.keystore fallback, env KEYSTORE_PATH)
  --alias <name>              key alias (default: flclash-nowhere, env KEY_ALIAS)
  --ndk <dir>                 NDK for llvm-readelf (default: env ANDROID_NDK_HOME or ./toolchain/android-ndk-r28c)
  --build-tools <dir>         dir with zipalign/apksigner/aapt2 (default: env ANDROID_BUILD_TOOLS or ./toolchain/android-16)
  --expected-official-sha256 <hex>  pinned official APK digest
  --expected-tsnet-sha256 <hex>     pinned official libconcord_tsnet.so digest
  --expected-cert-sha256 <hex>      assert signer certificate fingerprint
                              (default: the published fingerprint; a
                              different value is recorded and is not
                              release-grade; empty is an error)
  --expected-version-code <n>       assert badging versionCode
  --expected-lib-sha256 <hex> assert the libconcord.so being signed
  --release-record-in <path>  release/build record whose
                              libconcord-sha256 the library must match
                              and whose version must equal --version
  --expected-concord-commit <sha>  Concord baseline commit (default: 75f4014...63400)
  --patch-file <path>         integration patch that must be applied exactly
                              (default: ../nowhere-concord-097.patch)
  --allow-unpinned            warn instead of failing on official/tsnet/lib
                              hash or source-identity mismatch (experiments)
  --allow-toolchain-mismatch  warn instead of failing on toolchain binary
                              hash mismatch
  --allow-cargo-home-config   allow the ancestor/.cargo check to pass a
                              $CARGO_HOME config the build was allowed to
                              use (normally taken from the build record)
  --force                     overwrite --out / release record if they exist
                              (recorded; not release-grade)
  --check-source-only         run the source-identity checks first, then
                              the library-record checks (including
                              build-record version, release-grade and
                              record self-consistency), and exit;
                              nothing is signed and no password,
                              keystore, official APK or build-tools
                              are checked (the password file is not
                              even read). Cannot be combined with any
                              --allow-* (exit 2). With a pin override
                              it reports NOT full-pin instead of
                              claiming a full-pin pass ("full-pin"
                              there is only about the source/record
                              pins; a check-only run does not
                              determine release-grade). If the library
                              is missing, the source result is
                              reported and the exit code is 1.
  --release-record <path>     release record file (default: <out>.release.txt)
Password: prefer KEYSTORE_PASSWORD_FILE (600-permission file -- a
group/other-readable or foreign-owned password file is refused --
first line; and KEY_PASSWORD_FILE if different) so the password stays
out of shell history. KEYSTORE_PASSWORD / KEY_PASSWORD environment
variables are also accepted; the two sources are recorded
separately (ks-password-source / key-password-source, plus the
combined password-source), and if either password came from the
environment the run is not release-grade. The keystore itself
must be owner-only (chmod 600) and owned by the invoking user
unless --allow-unpinned; the legacy in-tree keystore location
is likewise not release-grade. Either way the password is
unset from this script's environment
and passed only to apksigner (env:), never in argv and never inherited
by other child processes. JAVA_HOME is honoured; a JDK under
./toolchain/jdk-* next to this script is used when JAVA_HOME is unset.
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
    --flclash-version) need_arg "$1" $#; FLCLASH_VERSION="$2"; shift 2 ;;
    --concord-dir) need_arg "$1" $#; CONCORD_DIR="$2"; shift 2 ;;
    --official-apk) need_arg "$1" $#; OFFICIAL_APK="$2"; OFFICIAL_EXPLICIT=1; shift 2 ;;
    --lib) need_arg "$1" $#; LIB="$2"; shift 2 ;;
    --out) need_arg "$1" $#; OUT="$2"; OUT_EXPLICIT=1; shift 2 ;;
    --keystore) need_arg "$1" $#; KEYSTORE="$2"; KEYSTORE_LOCATION="flag"; shift 2 ;;
    --alias) need_arg "$1" $#; KEY_ALIAS="$2"; shift 2 ;;
    --ndk) need_arg "$1" $#; NDK="$2"; shift 2 ;;
    --build-tools) need_arg "$1" $#; BUILD_TOOLS="$2"; shift 2 ;;
    --expected-official-sha256) need_arg "$1" $#; EXPECTED_OFFICIAL_SHA256="$2"; shift 2 ;;
    --expected-tsnet-sha256) need_arg "$1" $#; EXPECTED_TSNET_SHA256="$2"; shift 2 ;;
    --expected-cert-sha256) need_arg "$1" $#; EXPECTED_CERT_SHA256="$2"; shift 2 ;;
    --expected-version-code) need_arg "$1" $#; EXPECTED_VERSION_CODE="$2"; shift 2 ;;
    --expected-lib-sha256) need_arg "$1" $#; EXPECTED_LIB_SHA256="$2"; shift 2 ;;
    --release-record-in) need_arg "$1" $#; RELEASE_RECORD_IN="$2"; shift 2 ;;
    --expected-concord-commit) need_arg "$1" $#; EXPECTED_CONCORD_COMMIT="$2"; shift 2 ;;
    --patch-file) need_arg "$1" $#; PATCH_FILE="$2"; shift 2 ;;
    --allow-unpinned) ALLOW_UNPINNED=1; shift ;;
    --allow-toolchain-mismatch) ALLOW_TOOLCHAIN_MISMATCH=1; shift ;;
    --allow-cargo-home-config) ALLOW_CARGO_HOME_CONFIG=1; shift ;;
    --force) FORCE=1; shift ;;
    --check-source-only) CHECK_SOURCE_ONLY=1; shift ;;
    --release-record) need_arg "$1" $#; RELEASE_RECORD="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

pin_check() { # name actual expected
  if [ "$2" != "$3" ]; then
    if [ "$ALLOW_UNPINNED" = 1 ]; then
      echo "warning: $1 is $2, expected $3 (--allow-unpinned)" >&2
    else
      fail "$1 is $2, expected $3 (wrong baseline? see upgrade checklist in header)"
    fi
  fi
}
record_value() { # file key -> value of first "key:" line, or empty
  # Fixed-string "key:" prefix (the key is never a regex, so
  # ld.lld cannot match ldXlld and libc++ needs no escaping),
  # matching record_duplicate_keys' ^[^:[:space:]]+: grammar: no
  # space after the colon is required, and at most one separator
  # space is stripped, so "key:  yes" reads as " yes", not "yes".
  RECORD_VALUE_KEY="$2" awk '
    index($0, ENVIRON["RECORD_VALUE_KEY"] ":") == 1 {
      value = substr($0, length(ENVIRON["RECORD_VALUE_KEY"]) + 2)
      sub(/^ /, "", value)
      sub(/\r$/, "", value)
      print value
      exit
    }' "$1" 2>/dev/null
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
    if [ "$ALLOW_TOOLCHAIN_MISMATCH" = 1 ]; then
      echo "warning: $1 binary SHA-256 is $CHECKED_SHA256, expected $3 (--allow-toolchain-mismatch)" >&2
    else
      fail "$1 binary SHA-256 is $CHECKED_SHA256, expected $3 (toolchain changed?)"
    fi
  fi
}
# Host tools: hashed and recorded; a mismatch with the recorded
# observation downgrades the grade instead of failing signing.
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
case "$FLCLASH_VERSION" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) fail "--flclash-version must look like x.y.z: '$FLCLASH_VERSION'" ;;
esac
case "$FLCLASH_VERSION" in
  *[!0-9.]*|*..*|.*|*.|*.*.*.*)
    fail "--flclash-version must be exactly three numeric components x.y.z: '$FLCLASH_VERSION'" ;;
esac
case "$EXPECTED_VERSION_CODE" in
  *[!0-9]*|'') fail "--expected-version-code must be numeric: '$EXPECTED_VERSION_CODE'" ;;
esac
case "$EXPECTED_MIN_SDK" in
  *[!0-9]*|'') fail "EXPECTED_MIN_SDK must be numeric: '$EXPECTED_MIN_SDK'" ;;
esac
case "$SOURCE_DATE_EPOCH" in
  *[!0-9]*|'') fail "SOURCE_DATE_EPOCH must be a non-negative integer: '$SOURCE_DATE_EPOCH'" ;;
esac
[ "${#SOURCE_DATE_EPOCH}" -le 10 ] \
  || fail "SOURCE_DATE_EPOCH out of zip timestamp range (315532800..4354819198): '$SOURCE_DATE_EPOCH'"
if [ "$SOURCE_DATE_EPOCH" -lt 315532800 ] || [ "$SOURCE_DATE_EPOCH" -gt 4354819198 ]; then
  fail "SOURCE_DATE_EPOCH out of zip timestamp range (315532800..4354819198): '$SOURCE_DATE_EPOCH'"
fi
case "$KEY_ALIAS" in
  *[!A-Za-z0-9._-]*|'') fail "--alias has unexpected characters: '$KEY_ALIAS'" ;;
esac
is_lower_hex "$EXPECTED_CONCORD_COMMIT" 40 \
  || fail "--expected-concord-commit must be 40 lowercase hex: '$EXPECTED_CONCORD_COMMIT'"
for pin in "$EXPECTED_OFFICIAL_SHA256" "$EXPECTED_TSNET_SHA256" \
           "$EXPECTED_ZIPALIGN_SHA256" "$EXPECTED_AAPT2_SHA256" \
           "$EXPECTED_APKSIGNER_JAR_SHA256" \
           "$EXPECTED_APKSIGNER_WRAPPER_SHA256" "$EXPECTED_READELF_SHA256" \
           "$EXPECTED_JAVA_SHA256" "$EXPECTED_ZIP_SHA256" \
           "$EXPECTED_UNZIP_SHA256" "$EXPECTED_PYTHON3_SHA256" \
           "$EXPECTED_GIT_SHA256"; do
  [ "$pin" = none ] || is_lower_hex "$pin" 64 \
    || fail "expected SHA-256 pin must be 64 lowercase hex or 'none': '$pin'"
done
if [ -n "$EXPECTED_LIB_SHA256" ]; then
  is_lower_hex "$EXPECTED_LIB_SHA256" 64 \
    || fail "--expected-lib-sha256 must be 64 lowercase hex: '$EXPECTED_LIB_SHA256'"
fi
# Certificate fingerprint is required: default is the published
# value, an explicitly empty value is an error (not "skip check").
[ -n "$EXPECTED_CERT_SHA256" ] \
  || fail "--expected-cert-sha256 must not be empty (default is the published fingerprint; pass a different 64-hex value for a different key)"
is_lower_hex "$EXPECTED_CERT_SHA256" 64 \
  || fail "--expected-cert-sha256 must be 64 lowercase hex: '$EXPECTED_CERT_SHA256'"
for path_value in "$CONCORD_DIR" "$OFFICIAL_APK" "$OUT" "$KEYSTORE" "$NDK" "$BUILD_TOOLS"; do
  require_single_line "path parameter" "$path_value"
done
# OUT/RELEASE_RECORD defaults were computed from VERSION/FLCLASH_VERSION
# before validation; recompute them now that both are known-good, but
# only where the caller did not set them explicitly.
if [ -z "${OUT_APK:-}" ] && [ -z "${OUT_EXPLICIT:-}" ]; then
  OUT="$SCRIPT_DIR/FlClash-$FLCLASH_VERSION-$VERSION-arm64.apk"
fi
if [ -z "${OFFICIAL_APK_ENV:-}" ] && [ -z "${OFFICIAL_EXPLICIT:-}" ]; then
  OFFICIAL_APK="$SCRIPT_DIR/FlClash-$FLCLASH_VERSION-android-arm64.apk"
fi

ALLOW_FLAGS=""
[ "$ALLOW_UNPINNED" = 1 ] && ALLOW_FLAGS="$ALLOW_FLAGS --allow-unpinned"
[ "$ALLOW_TOOLCHAIN_MISMATCH" = 1 ] && ALLOW_FLAGS="$ALLOW_FLAGS --allow-toolchain-mismatch"
[ "$ALLOW_CARGO_HOME_CONFIG" = 1 ] && ALLOW_FLAGS="$ALLOW_FLAGS --allow-cargo-home-config"
ALLOW_FLAGS="${ALLOW_FLAGS# }"
if [ "$CHECK_SOURCE_ONLY" = 1 ] && [ -n "$ALLOW_FLAGS" ]; then
  echo "error: --check-source-only cannot be combined with $ALLOW_FLAGS;" >&2
  echo "       a check-only run must be a full-pin check or fail (exit 2)" >&2
  exit 2
fi
if [ -n "$NEUTRALIZED_ENV" ]; then
  echo "warning: ignoring inherited environment that could inject into signing tools: $NEUTRALIZED_ENV" >&2
fi
ENV_OVERRIDES="$(env_overrides_record NOWHERE_VERSION FLCLASH_VERSION \
  CONCORD_DIR OFFICIAL_APK LIBCONCORD OUT_APK KEYSTORE_PATH KEY_ALIAS \
  ANDROID_NDK_HOME ANDROID_BUILD_TOOLS EXPECTED_OFFICIAL_SHA256 \
  EXPECTED_TSNET_SHA256 EXPECTED_CERT_SHA256 EXPECTED_PACKAGE \
  EXPECTED_VERSION_CODE EXPECTED_MIN_SDK EXPECTED_LIB_SHA256 \
  RELEASE_RECORD_IN EXPECTED_CONCORD_COMMIT PATCH_FILE \
  EXPECTED_ZIPALIGN_SHA256 EXPECTED_AAPT2_SHA256 \
  EXPECTED_APKSIGNER_JAR_SHA256 EXPECTED_APKSIGNER_WRAPPER_SHA256 \
  EXPECTED_READELF_SHA256 EXPECTED_JAVA_SHA256 EXPECTED_ZIP_SHA256 \
  EXPECTED_UNZIP_SHA256 EXPECTED_PYTHON3_SHA256 EXPECTED_GIT_SHA256 \
  RELEASE_RECORD SOURCE_DATE_EPOCH JAVA_HOME CARGO_HOME)"
PATH_SHA256="$(printf '%s' "$PATH" | sha256_stdin)"
# Resolve and hash python3/git before they execute the source
# check; the check itself is told the absolute git path.
SOURCE_CHECK_PYTHON3="$(tool_path python3)"
[ -n "$SOURCE_CHECK_PYTHON3" ] || fail "python3 not on PATH (used for entry comparison and the tree check)"
SOURCE_CHECK_GIT="$(tool_path git)"
[ -n "$SOURCE_CHECK_GIT" ] || fail "git not on PATH (used for the source-identity check)"
export SOURCE_CHECK_PYTHON3 SOURCE_CHECK_GIT
PYTHON3_SHA256="$(sha256_of "$SOURCE_CHECK_PYTHON3")"
GIT_SHA256="$(sha256_of "$SOURCE_CHECK_GIT")"
grade_tool_hash python3 "$PYTHON3_SHA256" "$EXPECTED_PYTHON3_SHA256"
grade_tool_hash git "$GIT_SHA256" "$EXPECTED_GIT_SHA256"
# Script identity: which exact scripts produced this record.
SWAP_SCRIPT_SHA256="$(sha256_of "$SCRIPT_DIR/swap-and-sign.sh")"
if [ -f "$SCRIPT_DIR/build-libconcord.sh" ]; then
  BUILD_SCRIPT_SHA256="$(sha256_of "$SCRIPT_DIR/build-libconcord.sh")"
else
  BUILD_SCRIPT_SHA256="none"
fi
if [ -f "$ROOT_DIR/.github/workflows/ci.yml" ]; then
  CI_YML_SHA256="$(sha256_of "$ROOT_DIR/.github/workflows/ci.yml")"
else
  CI_YML_SHA256="none"
fi

[ -d "$CONCORD_DIR" ] && CONCORD_DIR="$(cd "$CONCORD_DIR" && pwd -P)"
[ -n "$LIB" ] || LIB="$CONCORD_DIR/target/aarch64-linux-android/release/libconcord.so"
require_single_line "--lib" "$LIB"
# Library existence is checked after the source-identity checks, so
# --check-source-only reports the source result even when no library
# has been built yet (and then exits 1: library checks did not run).
LIB_PRESENT=0
[ -f "$LIB" ] && LIB_PRESENT=1
if [ "$CHECK_SOURCE_ONLY" != 1 ]; then
  [ -f "$OFFICIAL_APK" ] || fail "official APK not found: $OFFICIAL_APK"
  [ -f "$KEYSTORE" ] || fail "keystore not found: $KEYSTORE (default: ~/.config/flclash-nowhere/flclash-nowhere.keystore; use --keystore or KEYSTORE_PATH)"
  if [ "$KEYSTORE_LOCATION" = in-tree-legacy ]; then
    echo "warning: using legacy in-tree keystore $KEYSTORE; move it to ~/.config/flclash-nowhere/ so it cannot be committed by accident (the legacy location is not release-grade)" >&2
  fi
  ks_mode="$(stat_mode "$KEYSTORE")"
  if [ $((8#$ks_mode & 8#077)) -ne 0 ]; then
    if [ "$ALLOW_UNPINNED" = 1 ]; then
      echo "warning: keystore $KEYSTORE is group/other-accessible (mode $ks_mode); chmod 600 it (--allow-unpinned)" >&2
    else
      fail "keystore $KEYSTORE is group/other-accessible (mode $ks_mode); chmod 600 it first"
    fi
  fi
  ks_owner="$(stat_owner "$KEYSTORE")"
  if [ "$ks_owner" != "$(id -u)" ]; then
    if [ "$ALLOW_UNPINNED" = 1 ]; then
      echo "warning: keystore $KEYSTORE is owned by uid $ks_owner, not $(id -u) (--allow-unpinned)" >&2
    else
      fail "keystore $KEYSTORE is owned by uid $ks_owner, not $(id -u); refusing to sign with a foreign-owned keystore"
    fi
  fi
  [ -n "$(tool_path zip)" ] || fail "zip not on PATH"
  [ -n "$(tool_path unzip)" ] || fail "unzip not on PATH"
  for tool in zipalign apksigner aapt2; do
    [ -x "$BUILD_TOOLS/$tool" ] || fail "$tool not found in build-tools dir: $BUILD_TOOLS"
  done
fi
if [ "$CHECK_SOURCE_ONLY" != 1 ] && [ "$HOST_TAG" = unsupported ]; then
  fail "unsupported build host: $(uname -s)-$(uname -m)"
fi
READELF="$NDK/toolchains/llvm/prebuilt/$HOST_TAG/bin/llvm-readelf"
[ "$CHECK_SOURCE_ONLY" = 1 ] || [ -x "$READELF" ] || fail "llvm-readelf not found: $READELF"

if [ -z "${JAVA_HOME:-}" ]; then
  for jdk in "$SCRIPT_DIR"/toolchain/jdk-*; do
    [ -x "$jdk/bin/java" ] && JAVA_HOME="$jdk" && break
  done
fi
[ -n "${JAVA_HOME:-}" ] && export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH"

# Password capture: read from file (first line) or environment, then
# unset from this script's environment so no child process inherits it.
# It is re-supplied only on the apksigner invocation below (env:), so
# it never appears in argv either. --check-source-only signs nothing
# and must not read the password file at all.
KS_PW=""
KEY_PW=""
PASSWORD_SOURCE="none"
KS_PASSWORD_SOURCE="none"
KEY_PASSWORD_SOURCE="none"
if [ "$CHECK_SOURCE_ONLY" != 1 ]; then
  KS_PW="${KEYSTORE_PASSWORD:-}"
  KEY_PW="${KEY_PASSWORD:-}"
  [ -n "$KS_PW" ] && KS_PASSWORD_SOURCE="env"
  [ -n "$KEY_PW" ] && KEY_PASSWORD_SOURCE="env"
fi
check_password_file() { # path: regular, owner-only, own uid
  [ -f "$1" ] || fail "password file not found: $1"
  local mode owner
  mode="$(stat_mode "$1")"
  if [ $((8#$mode & 8#077)) -ne 0 ]; then
    fail "password file $1 is group/other-accessible (mode $mode); chmod 600 it first"
  fi
  owner="$(stat_owner "$1")"
  [ "$owner" = "$(id -u)" ] \
    || fail "password file $1 is owned by uid $owner, not $(id -u); refusing to read it"
}
if [ "$CHECK_SOURCE_ONLY" != 1 ] && [ -n "${KEYSTORE_PASSWORD_FILE:-}" ]; then
  check_password_file "$KEYSTORE_PASSWORD_FILE"
  IFS= read -r KS_PW < "$KEYSTORE_PASSWORD_FILE" || true
  KS_PASSWORD_SOURCE="file"
  KS_PW="$(printf '%s' "$KS_PW" | tr -d '\r')"
fi
if [ "$CHECK_SOURCE_ONLY" != 1 ] && [ -n "${KEY_PASSWORD_FILE:-}" ]; then
  check_password_file "$KEY_PASSWORD_FILE"
  IFS= read -r KEY_PW < "$KEY_PASSWORD_FILE" || true
  KEY_PW="$(printf '%s' "$KEY_PW" | tr -d '\r')"
  KEY_PASSWORD_SOURCE="file"
fi
unset KEYSTORE_PASSWORD KEY_PASSWORD KEYSTORE_PASSWORD_FILE KEY_PASSWORD_FILE
[ "$CHECK_SOURCE_ONLY" = 1 ] || [ -n "$KS_PW" ] || fail "set KEYSTORE_PASSWORD_FILE (preferred) or KEYSTORE_PASSWORD"
if [ -z "$KEY_PW" ]; then
  KEY_PW="$KS_PW"
  KEY_PASSWORD_SOURCE="$KS_PASSWORD_SOURCE"
fi
# Combined source for the record/grade: "file" only when both
# passwords came from files (or the key password was derived
# from a file-sourced keystore password); any env involvement
# is recorded and is not release-grade.
if [ "$KS_PASSWORD_SOURCE" = file ] && [ "$KEY_PASSWORD_SOURCE" = file ]; then
  PASSWORD_SOURCE="file"
elif [ "$KS_PASSWORD_SOURCE" = env ] && [ "$KEY_PASSWORD_SOURCE" = env ]; then
  PASSWORD_SOURCE="env"
elif [ "$KS_PASSWORD_SOURCE" = none ] && [ "$KEY_PASSWORD_SOURCE" = none ]; then
  PASSWORD_SOURCE="none"
else
  PASSWORD_SOURCE="env+file"
fi

# --- Output must not clobber anything -------------------------------------
[ -n "$RELEASE_RECORD" ] || RELEASE_RECORD="${OUT%.apk}.release.txt"
require_single_line "--release-record" "$RELEASE_RECORD"
# A directory as --out/--release-record is refused even with
# --force (publishing would otherwise move the staged file inside
# the directory) and even in check-only mode, so the parameter
# error surfaces before any source/signing work.
if [ -d "$OUT" ]; then
  fail "--out is a directory: $OUT (refusing even with --force)"
fi
if [ -d "$RELEASE_RECORD" ]; then
  fail "--release-record is a directory: $RELEASE_RECORD (refusing even with --force)"
fi
if [ "$FORCE" != 1 ] && [ "$CHECK_SOURCE_ONLY" != 1 ]; then
  # -L as well as -e: a dangling symlink at the output path is an
  # existing output (and publishing must never write through it).
  if [ -e "$OUT" ] || [ -L "$OUT" ]; then
    fail "output already exists: $OUT (use --force to overwrite, or bump --version)"
  fi
  if [ -e "$RELEASE_RECORD" ] || [ -L "$RELEASE_RECORD" ]; then
    fail "release record already exists: $RELEASE_RECORD (use --force to overwrite)"
  fi
fi
resolve_path() { # absolute path with the parent directory resolved
  local dir base
  dir="$(dirname "$1")"; base="$(basename "$1")"
  if [ -d "$dir" ]; then
    printf '%s/%s' "$(cd "$dir" && pwd -P)" "$base"
  else
    printf '%s' "$1"
  fi
}
OUT_RESOLVED="$(resolve_path "$OUT")"
for protected in "$OFFICIAL_APK" "$LIB" "$KEYSTORE"; do
  if [ "$(resolve_path "$protected")" = "$OUT_RESOLVED" ]; then
    fail "--out must not overwrite its own input: $protected"
  fi
  if [ "$(resolve_path "$protected")" = "$(resolve_path "$RELEASE_RECORD")" ]; then
    fail "--release-record must not overwrite an input: $protected"
  fi
done
[ "$OUT_RESOLVED" != "$(resolve_path "$RELEASE_RECORD")" ] \
  || fail "--out and --release-record must be different files"

# --- Source identity: baseline commit + patch applied ----------------------
[ -n "$PATCH_FILE" ] || PATCH_FILE="$ROOT_DIR/nowhere-concord-097.patch"
case "$PATCH_FILE" in
  \~/*) PATCH_FILE="$HOME/${PATCH_FILE#\~/}" ;;
  /*) ;;
  *) PATCH_FILE="$PWD/$PATCH_FILE" ;;
esac
require_single_line "--patch-file" "$PATCH_FILE"
# Pin-overrides: every pin-class value differing from its
# built-in default, however set (env or flag). Any entry forces
# release-grade: no. Output paths, keystore path and alias are
# not pins (certificate fingerprint is asserted instead).
PIN_OVERRIDES=""
pin_override_if_diff() { # name actual default
  if [ "$2" != "$3" ]; then
    PIN_OVERRIDES="${PIN_OVERRIDES:+$PIN_OVERRIDES }$1"
  fi
}
pin_override_if_diff FLCLASH_VERSION "$FLCLASH_VERSION" "$DEFAULT_FLCLASH_VERSION"
pin_override_if_diff EXPECTED_OFFICIAL_SHA256 \
  "$EXPECTED_OFFICIAL_SHA256" "$DEFAULT_OFFICIAL_SHA256"
pin_override_if_diff EXPECTED_TSNET_SHA256 \
  "$EXPECTED_TSNET_SHA256" "$DEFAULT_TSNET_SHA256"
pin_override_if_diff EXPECTED_CERT_SHA256 \
  "$EXPECTED_CERT_SHA256" "$PUBLISHED_CERT_SHA256"
pin_override_if_diff EXPECTED_PACKAGE "$EXPECTED_PACKAGE" "$DEFAULT_PACKAGE"
pin_override_if_diff EXPECTED_VERSION_CODE \
  "$EXPECTED_VERSION_CODE" "$DEFAULT_VERSION_CODE"
pin_override_if_diff EXPECTED_MIN_SDK "$EXPECTED_MIN_SDK" "$DEFAULT_MIN_SDK"
pin_override_if_diff EXPECTED_CONCORD_COMMIT \
  "$EXPECTED_CONCORD_COMMIT" "$DEFAULT_CONCORD_COMMIT"
pin_override_if_diff PATCH_FILE \
  "$(canonical_path "$PATCH_FILE")" \
  "$(canonical_path "$ROOT_DIR/nowhere-concord-097.patch")"
pin_override_if_diff CONCORD_DIR \
  "$(canonical_path "$CONCORD_DIR")" \
  "$(canonical_path "$ROOT_DIR/concord-097")"
pin_override_if_diff OFFICIAL_APK \
  "$(canonical_path "$OFFICIAL_APK")" \
  "$(canonical_path "$SCRIPT_DIR/FlClash-$DEFAULT_FLCLASH_VERSION-android-arm64.apk")"
pin_override_if_diff LIBCONCORD \
  "$(canonical_path "$LIB")" \
  "$(canonical_path "$ROOT_DIR/concord-097/target/aarch64-linux-android/release/libconcord.so")"
pin_override_if_diff ANDROID_NDK_HOME \
  "$(canonical_path "$NDK")" \
  "$(canonical_path "$SCRIPT_DIR/toolchain/android-ndk-r28c")"
pin_override_if_diff ANDROID_BUILD_TOOLS \
  "$(canonical_path "$BUILD_TOOLS")" \
  "$(canonical_path "$SCRIPT_DIR/toolchain/android-16")"
pin_override_if_diff SOURCE_DATE_EPOCH \
  "$SOURCE_DATE_EPOCH" "$DEFAULT_SOURCE_DATE_EPOCH"
for pin_name in EXPECTED_ZIPALIGN_SHA256 EXPECTED_AAPT2_SHA256 \
    EXPECTED_APKSIGNER_JAR_SHA256 EXPECTED_APKSIGNER_WRAPPER_SHA256 \
    EXPECTED_READELF_SHA256 EXPECTED_JAVA_SHA256 EXPECTED_ZIP_SHA256 \
    EXPECTED_UNZIP_SHA256 EXPECTED_PYTHON3_SHA256 EXPECTED_GIT_SHA256; do
  default_name="DEFAULT_${pin_name#EXPECTED_}"
  pin_override_if_diff "$pin_name" "${!pin_name}" "${!default_name}"
done
[ -z "${CARGO_HOME:-}" ] || PIN_OVERRIDES="${PIN_OVERRIDES:+$PIN_OVERRIDES }CARGO_HOME"
if [ -n "${JAVA_HOME:-}" ] && \
   [ "$(canonical_path "$JAVA_HOME")" != "$(canonical_path "$SCRIPT_DIR/toolchain/jdk-21.0.13.1+2")" ]; then
  PIN_OVERRIDES="${PIN_OVERRIDES:+$PIN_OVERRIDES }JAVA_HOME"
fi
if [ -n "$PIN_OVERRIDES" ]; then
  echo "note: pin-overrides past the built-in defaults: $PIN_OVERRIDES (release-grade: no)" >&2
fi
# If the build was explicitly allowed a $CARGO_HOME config, that is
# recorded in the build record; honour exactly that allowance in
# the ancestor-.cargo check (the record's release-grade: no is
# enforced below). --allow-cargo-home-config here does the same.
BUILD_RECORD_PEEK="${LIB%.so}.build.txt"
if [ "$ALLOW_CARGO_HOME_CONFIG" != 1 ] && [ -f "$BUILD_RECORD_PEEK" ]; then
  case " $(record_value "$BUILD_RECORD_PEEK" allow-flags) " in
    *" --allow-cargo-home-config "*) ALLOW_CARGO_HOME_CONFIG=1 ;;
  esac
fi
PATCH_SHA256=""
CONCORD_HEAD="unknown"
if [ -f "$PATCH_FILE" ]; then
  PATCH_SHA256="$(sha256_of "$PATCH_FILE")"
  # Tree-vs-patch first: it inspects .git/config and .git/info/*
  # from the filesystem before any git invocation can act on them.
  if [ -e "$CONCORD_DIR/.git" ]; then
    # --check-source-only does not sign and does not check the
    # cargo-home config; keep the ancestor check consistent with
    # that statement whatever the layout (a real signing run
    # honours the build record's allowance only).
    allow_cargo_home_check="$ALLOW_CARGO_HOME_CONFIG"
    [ "$CHECK_SOURCE_ONLY" = 1 ] && allow_cargo_home_check=1
    if ! SOURCE_CHECK_ALLOW_CARGO_HOME_CONFIG="$allow_cargo_home_check" \
        verify_tree_matches_patch "$CONCORD_DIR" "$PATCH_FILE"; then
      if [ "$ALLOW_UNPINNED" = 1 ]; then
        echo "warning: Concord tree is not exactly baseline + patch (--allow-unpinned)" >&2
      else
        fail "Concord tree is not exactly baseline + patch (see above; refusing to sign)"
      fi
    fi
  fi
  if git -C "$CONCORD_DIR" rev-parse --git-dir >/dev/null 2>&1; then
    CONCORD_HEAD="$(git -C "$CONCORD_DIR" rev-parse HEAD)"
    if [ "$CONCORD_HEAD" != "$EXPECTED_CONCORD_COMMIT" ]; then
      pin_check "Concord HEAD commit" "$CONCORD_HEAD" "$EXPECTED_CONCORD_COMMIT"
    fi
    echo "source: Concord HEAD $CONCORD_HEAD"
  elif [ "$ALLOW_UNPINNED" = 1 ]; then
    echo "warning: $CONCORD_DIR is not a git checkout; baseline commit unverified (--allow-unpinned)" >&2
  else
    fail "Concord tree at $CONCORD_DIR is not a git checkout; cannot verify baseline commit $EXPECTED_CONCORD_COMMIT"
  fi
  if git -C "$CONCORD_DIR" apply --reverse --check "$PATCH_FILE" 2>/dev/null; then
    echo "source: patch $(basename "$PATCH_FILE") applied exactly (sha256 $PATCH_SHA256)"
  elif [ "$ALLOW_UNPINNED" = 1 ]; then
    echo "warning: patch $PATCH_FILE is not applied exactly to $CONCORD_DIR (--allow-unpinned)" >&2
  else
    fail "patch $PATCH_FILE is not applied exactly to $CONCORD_DIR (reverse-check failed; refusing to sign a library from an unverified tree)"
  fi
else
  # No marker-file downgrade (see build-libconcord.sh): without the
  # patch the tree identity is unverifiable.
  if [ "$ALLOW_UNPINNED" = 1 ]; then
    echo "warning: patch file not found: $PATCH_FILE; tree identity unverified (--allow-unpinned)" >&2
  else
    fail "patch file not found: $PATCH_FILE (cannot verify the tree is baseline + patch; refusing to sign)"
  fi
fi

if [ "$LIB_PRESENT" != 1 ]; then
  if [ "$CHECK_SOURCE_ONLY" = 1 ]; then
    if [ -n "$PIN_OVERRIDES" ]; then
      echo "source checks passed for $VERSION (NOT full-pin: pin-overrides: $PIN_OVERRIDES; signing would be release-grade: no)"
    elif [ "$GRADE_OK" != 1 ]; then
      echo "source checks passed for $VERSION (source pins at built-in defaults, no --allow-*; but NOT release-grade: a host/tool downgrade already applies, see above)"
    else
      echo "source checks passed for $VERSION (source pins at built-in defaults, no --allow-*; release-grade itself is not determined by a check-only run)"
    fi
    echo "library-record checks NOT run: libconcord.so not found: $LIB" >&2
    echo "not checked by --check-source-only: official APK, tsnet, toolchain, certificate, signing"
    exit 1
  fi
  fail "libconcord.so not found: $LIB (run build-libconcord.sh first)"
fi

# --- Library identity: must match build/release record ---------------------
lib_sha="$(sha256_of "$LIB")"
BUILD_RECORD="${LIB%.so}.build.txt"
lib_identity_checked=0
BUILD_RELEASE_GRADE="unknown"
BUILD_ALLOW_FLAGS="unknown"
BUILD_PIN_OVERRIDES="unknown"
# Record self-consistency: a record claiming release-grade: yes
# must not contradict itself. allow-flags/pin-overrides must be
# none, pin values recorded in env-overrides must equal the
# built-in defaults, and recorded toolchain hashes must equal
# the pins. Any contradiction (or a missing pin-overrides line,
# as in pre-pin-overrides records) downgrades the effective
# grade to no, which the grade check below then refuses unless
# --allow-unpinned. This catches the old failure mode where a
# record said allow-flags: --allow-* plus release-grade: yes and
# was accepted as full-pin.
RECORD_INCONSISTENCIES=""
note_inconsistent() {
  RECORD_INCONSISTENCIES="${RECORD_INCONSISTENCIES:+$RECORD_INCONSISTENCIES; }$1"
}
check_record_value() { # record key expected
  local value
  value="$(record_value "$1" "$2")"
  if [ "$value" != "$3" ]; then
    note_inconsistent "$2 is '${value:-(missing)}', expected '$3'"
  fi
}
check_record_value_if_present() { # record key expected
  local value
  value="$(record_value "$1" "$2")"
  if [ -n "$value" ] && [ "$value" != "$3" ]; then
    note_inconsistent "$2 is '$value', expected '$3'"
  fi
}
# Path-valued pin in env-overrides: empty means the default was
# used; otherwise the canonical path must equal the default's
# (an equivalent absolute path, e.g. with a symlinked component
# or a trailing slash, is the same pin; a relative value is also
# tried against the repository/script roots, where the defaults
# live). Anything else is a pin override the record failed to
# declare in pin-overrides.
check_env_path_pin() { # name value default
  [ -z "$2" ] && return 0
  local want
  want="$(canonical_path "$3")"
  if [ "$(canonical_path "$2")" = "$want" ] \
     || [ "$(canonical_path "$ROOT_DIR/$2")" = "$want" ] \
     || [ "$(canonical_path "$SCRIPT_DIR/$2")" = "$want" ]; then
    return 0
  fi
  note_inconsistent "env-overrides $1=$2 is not the default $3"
}
check_record_env_pins() { # record: env-overrides vs defaults (allowlist)
  local rec_env entry name value seen=" "
  rec_env="$(record_value "$1" env-overrides)"
  if [ -z "$rec_env" ]; then
    note_inconsistent "env-overrides is (missing)"
    return 0
  fi
  [ "$rec_env" = none ] && return 0
  while IFS= read -r -d ';' entry || [ -n "$entry" ]; do
    entry="${entry# }"
    # The heredoc's trailing newline arrives as a final
    # whitespace-only entry; it is not a name=value pair.
    case "$entry" in
      ''|*[![:space:]]*) ;;
      *) continue ;;
    esac
    case "$entry" in
      *=*) ;;
      *) note_inconsistent "env-overrides entry '$entry' is not name=value"
         continue ;;
    esac
    name="${entry%%=*}"
    value="${entry#*=}"
    case "$seen" in
      *" $name "*)
        note_inconsistent "env-overrides $name appears twice"
        continue ;;
    esac
    seen="$seen$name "
    case "$name" in
      # Scalar pins: value must equal the built-in default
      # (empty also means the default was used).
      EXPECTED_CONCORD_COMMIT)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_CONCORD_COMMIT" ] || note_inconsistent "env-overrides $name=$value" ;;
      TSNET_SHA256|EXPECTED_TSNET_SHA256)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_TSNET_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_OFFICIAL_SHA256)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_OFFICIAL_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_CERT_SHA256)
        [ -z "$value" ] || [ "$value" = "$PUBLISHED_CERT_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_NDK_RELEASE)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_NDK_RELEASE" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_NDK_REVISION)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_NDK_REVISION" ] || note_inconsistent "env-overrides $name=$value" ;;
      SOURCE_DATE_EPOCH)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_SOURCE_DATE_EPOCH" ] || note_inconsistent "env-overrides $name=$value" ;;
      FLCLASH_VERSION)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_FLCLASH_VERSION" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_PACKAGE)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_PACKAGE" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_VERSION_CODE)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_VERSION_CODE" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_MIN_SDK)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_MIN_SDK" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_CLANG_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_CLANG_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_LLD_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_LLD_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_RUSTC_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_RUSTC_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_CARGO_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_CARGO_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_LLVM_AR_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_LLVM_AR_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_LLVM_RANLIB_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_LLVM_RANLIB_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_CLANG_WRAPPER_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_CLANG_WRAPPER_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_CLANGXX_WRAPPER_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_CLANGXX_WRAPPER_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_LIBCXX_STATIC_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_LIBCXX_STATIC_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_LIBCXXABI_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_LIBCXXABI_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_COMPILER_RT_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_COMPILER_RT_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_LIBSTD_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_LIBSTD_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_CMAKE_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_CMAKE_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_NINJA_SHA256)
        [ -z "$value" ] || [ "$value" = "$BUILD_PIN_NINJA_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_ZIPALIGN_SHA256)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_ZIPALIGN_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_AAPT2_SHA256)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_AAPT2_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_APKSIGNER_JAR_SHA256)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_APKSIGNER_JAR_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_APKSIGNER_WRAPPER_SHA256)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_APKSIGNER_WRAPPER_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_READELF_SHA256)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_READELF_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_JAVA_SHA256)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_JAVA_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_ZIP_SHA256)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_ZIP_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_UNZIP_SHA256)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_UNZIP_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_PYTHON3_SHA256)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_PYTHON3_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      EXPECTED_GIT_SHA256)
        [ -z "$value" ] || [ "$value" = "$DEFAULT_GIT_SHA256" ] || note_inconsistent "env-overrides $name=$value" ;;
      # Path pins: canonical path must equal the default's.
      CONCORD_DIR)
        check_env_path_pin "$name" "$value" "$ROOT_DIR/concord-097" ;;
      PATCH_FILE)
        check_env_path_pin "$name" "$value" "$ROOT_DIR/nowhere-concord-097.patch" ;;
      OFFICIAL_APK)
        check_env_path_pin "$name" "$value" "$SCRIPT_DIR/FlClash-$DEFAULT_FLCLASH_VERSION-android-arm64.apk" ;;
      LIBCONCORD)
        check_env_path_pin "$name" "$value" "$ROOT_DIR/concord-097/target/aarch64-linux-android/release/libconcord.so" ;;
      ANDROID_NDK_HOME)
        check_env_path_pin "$name" "$value" "$SCRIPT_DIR/toolchain/android-ndk-r28c" ;;
      ANDROID_BUILD_TOOLS)
        check_env_path_pin "$name" "$value" "$SCRIPT_DIR/toolchain/android-16" ;;
      JAVA_HOME)
        check_env_path_pin "$name" "$value" "$SCRIPT_DIR/toolchain/jdk-21.0.13.1+2" ;;
      # A set CARGO_HOME/RUSTUP_HOME is itself a pin override in
      # both scripts, so its presence contradicts grade yes.
      CARGO_HOME|RUSTUP_HOME)
        [ -z "$value" ] || note_inconsistent "env-overrides $name is set (a pin override)" ;;
      # Known non-pin parameters: recorded, grade-neutral.
      NOWHERE_VERSION|JOBS|KEY_ALIAS|KEYSTORE_PATH|OUT_APK|\
      RELEASE_RECORD|EXPECTED_LIB_SHA256|RELEASE_RECORD_IN)
        ;;
      *)
        note_inconsistent "env-overrides $name is not a known pin/parameter name" ;;
    esac
  done <<EOF_ENV_PINS
$rec_env;
EOF_ENV_PINS
}
if [ -n "$RELEASE_RECORD_IN" ] && [ ! -f "$RELEASE_RECORD_IN" ]; then
  pin_check "release-record-in file" "(missing: $RELEASE_RECORD_IN)" "an existing record"
fi
if [ -n "$EXPECTED_LIB_SHA256" ]; then
  pin_check "libconcord.so (vs --expected-lib-sha256)" "$lib_sha" "$EXPECTED_LIB_SHA256"
  lib_identity_checked=1
fi
for record in "$RELEASE_RECORD_IN" "$BUILD_RECORD"; do
  if [ -z "$record" ] || [ ! -f "$record" ]; then
    continue
  fi
  # Duplicate keys make "first line wins" ambiguous; refuse any
  # duplicated key, not just a subset (env-overrides and
  # neutralized-env included).
  dup_keys="$(record_duplicate_keys "$record")"
  if [ -n "$dup_keys" ]; then
    pin_check "duplicate keys in $(basename "$record")" \
      "$(printf '%s' "$dup_keys" | tr '\n' ' ')" "single"
  fi
  rec_lib="$(record_value "$record" libconcord-sha256)"
  if [ -n "$rec_lib" ]; then
    pin_check "libconcord.so (vs $(basename "$record"))" "$lib_sha" "$rec_lib"
    lib_identity_checked=1
    echo "library identity: matches $(basename "$record")"
  fi
  rec_commit="$(record_value "$record" concord-commit)"
  if [ -n "$rec_commit" ] && [ "$rec_commit" != "$EXPECTED_CONCORD_COMMIT" ]; then
    pin_check "build record concord-commit" "$rec_commit" "$EXPECTED_CONCORD_COMMIT"
  fi
  rec_patch="$(record_value "$record" patch-sha256)"
  if [ -n "$rec_patch" ] && [ "$rec_patch" != none ] && [ -n "$PATCH_SHA256" ] \
     && [ "$rec_patch" != "$PATCH_SHA256" ]; then
    pin_check "build record patch-sha256" "$rec_patch" "$PATCH_SHA256"
  fi
  # The tsnet pin recorded at build time and the pin asserted here are
  # two parameters for the same library; they must not contradict.
  rec_tsnet="$(record_value "$record" libconcord-tsnet-sha256)"
  if [ -n "$rec_tsnet" ] && [ "$rec_tsnet" != "$EXPECTED_TSNET_SHA256" ]; then
    pin_check "tsnet pin (build record vs --expected-tsnet-sha256)" \
      "$rec_tsnet" "$EXPECTED_TSNET_SHA256"
  fi
  # A library built and recorded as one release must not be signed
  # under another release's label. Both the build record next to
  # the library and a record handed in with --release-record-in
  # are held to the target version: repackaging the same library
  # under a new label needs a record for that label (or
  # --allow-unpinned, which downgrades this to a warning).
  rec_version="$(record_value "$record" version)"
  if [ -z "$rec_version" ]; then
    # An old record with no version line must not skip the version
    # check silently.
    pin_check "$(basename "$record") version" "(missing)" "$VERSION"
  elif [ "$rec_version" != "$VERSION" ]; then
    if [ "$record" = "$BUILD_RECORD" ]; then
      pin_check "build record version" "$rec_version" "$VERSION"
    else
      pin_check "release-record-in version" "$rec_version" "$VERSION"
    fi
  fi
  rec_grade="$(record_value "$record" release-grade)"
  # Record kind from its header line, so a build record passed
  # via --release-record-in is held to the build fields and a
  # release record to the release fields, wherever it sits.
  rec_kind="$(head -1 "$record" | tr -d '\r')"
  if [ "$rec_grade" = yes ]; then
    RECORD_INCONSISTENCIES=""
    check_record_value "$record" allow-flags none
    check_record_value "$record" pin-overrides none
    check_record_env_pins "$record"
    # Fields every grade-yes record must carry with the pinned
    # values (a missing line is an inconsistency, not a skip):
    check_record_value "$record" libconcord-sha256 "$lib_sha"
    check_record_value "$record" concord-commit "$EXPECTED_CONCORD_COMMIT"
    check_record_value "$record" patch-sha256 "${PATCH_SHA256:-(patch file present)}"
    check_record_value "$record" libconcord-tsnet-sha256 "$EXPECTED_TSNET_SHA256"
    check_record_value "$record" source-date-epoch "$DEFAULT_SOURCE_DATE_EPOCH"
    case "$rec_kind" in
      "flclash-nowhere build record")
        check_record_value "$record" cargo-home-config-sha256 none
        check_record_value "$record" ndk-release "$BUILD_PIN_NDK_RELEASE"
        check_record_value "$record" ndk-revision "$BUILD_PIN_NDK_REVISION"
        check_record_value "$record" rustc-version "$BUILD_PIN_RUSTC_VERSION"
        check_record_value "$record" clang-sha256 "$BUILD_PIN_CLANG_SHA256"
        check_record_value "$record" ld.lld-sha256 "$BUILD_PIN_LLD_SHA256"
        check_record_value "$record" rustc-sha256 "$BUILD_PIN_RUSTC_SHA256"
        check_record_value "$record" cargo-sha256 "$BUILD_PIN_CARGO_SHA256"
        check_record_value "$record" llvm-ar-sha256 "$BUILD_PIN_LLVM_AR_SHA256"
        check_record_value "$record" llvm-ranlib-sha256 "$BUILD_PIN_LLVM_RANLIB_SHA256"
        check_record_value "$record" clang-wrapper-sha256 "$BUILD_PIN_CLANG_WRAPPER_SHA256"
        check_record_value "$record" clangxx-wrapper-sha256 "$BUILD_PIN_CLANGXX_WRAPPER_SHA256"
        check_record_value "$record" "libc++-static-sha256" "$BUILD_PIN_LIBCXX_STATIC_SHA256"
        check_record_value "$record" "libc++abi-sha256" "$BUILD_PIN_LIBCXXABI_SHA256"
        check_record_value "$record" compiler-rt-sha256 "$BUILD_PIN_COMPILER_RT_SHA256"
        check_record_value "$record" libstd-sha256 "$BUILD_PIN_LIBSTD_SHA256"
        check_record_value "$record" cmake-sha256 "$BUILD_PIN_CMAKE_SHA256"
        check_record_value "$record" ninja-sha256 "$BUILD_PIN_NINJA_SHA256"
        check_record_value "$record" python3-sha256 "$DEFAULT_PYTHON3_SHA256"
        check_record_value "$record" git-sha256 "$DEFAULT_GIT_SHA256"
        check_record_value "$record" android-toolchain-cmake-sha256 "$BUILD_PIN_ANDROID_TOOLCHAIN_CMAKE_SHA256"
        check_record_value "$record" build-host Linux-x86_64
        ;;
      "flclash-nowhere release record")
        check_record_value "$record" build-release-grade yes
        check_record_value "$record" force no
        check_record_value "$record" password-source file
        check_record_value_if_present "$record" ks-password-source file
        check_record_value_if_present "$record" key-password-source file
        check_record_value "$record" official-apk-sha256 "$EXPECTED_OFFICIAL_SHA256"
        check_record_value "$record" signer-cert-sha256 "$EXPECTED_CERT_SHA256"
        rec_ks_location="$(record_value "$record" keystore-location)"
        case "$rec_ks_location" in
          home-config|env|flag) ;;
          *) note_inconsistent "keystore-location is '${rec_ks_location:-(missing)}' (the legacy in-tree location is not release-grade)" ;;
        esac
        ;;
      *)
        note_inconsistent "unknown record header '${rec_kind:-(missing)}'"
        ;;
    esac
    if [ -n "$RECORD_INCONSISTENCIES" ]; then
      echo "warning: $(basename "$record") claims release-grade: yes but is inconsistent ($RECORD_INCONSISTENCIES); treating it as release-grade: no" >&2
      rec_grade="no (inconsistent record)"
    fi
  fi
  if [ "$record" = "$BUILD_RECORD" ]; then
    BUILD_RELEASE_GRADE="$rec_grade"
    BUILD_ALLOW_FLAGS="$(record_value "$record" allow-flags)"
    BUILD_PIN_OVERRIDES="$(record_value "$record" pin-overrides)"
    # Script/tool identity across build and signing: a mismatch
    # does not refuse signing (scripts legitimately update), but
    # the release is then not the exact pinned process, so the
    # grade drops and the hashes are recorded for comparison.
    for pair in "build-script-sha256 $BUILD_SCRIPT_SHA256" \
                "swap-script-sha256 $SWAP_SCRIPT_SHA256" \
                "python3-sha256 $PYTHON3_SHA256" \
                "git-sha256 $GIT_SHA256"; do
      rec_key="${pair%% *}"
      rec_want="${pair#* }"
      rec_got="$(record_value "$record" "$rec_key")"
      if [ "$rec_got" != "$rec_want" ]; then
        echo "warning: build record $rec_key is '${rec_got:-(missing)}', this run has $rec_want; not release-grade" >&2
        GRADE_OK=0
      fi
    done
    if [ "$BUILD_RELEASE_GRADE" != yes ]; then
      # Covers release-grade: no (build used an --allow-* or a
      # pin override), an inconsistent record, and a missing
      # line (old record: grade unknown).
      pin_check "build record release-grade" \
        "${BUILD_RELEASE_GRADE:-(missing)}" "yes"
    fi
  elif [ -n "$RELEASE_RECORD_IN" ] && [ "$record" = "$RELEASE_RECORD_IN" ]; then
    # A previous record handed in explicitly is held to the same
    # standard: grade no (or missing/inconsistent) is refused
    # unless --allow-unpinned, exactly like the build record.
    if [ "$rec_grade" != yes ]; then
      pin_check "release-record-in release-grade" \
        "${rec_grade:-(missing)}" "yes"
    fi
  fi
done
if [ -n "$EXPECTED_LIB_SHA256" ] && [ ! -f "$BUILD_RECORD" ] \
   && { [ -z "$RELEASE_RECORD_IN" ] || [ ! -f "$RELEASE_RECORD_IN" ]; }; then
  # A bare hash pin has no version or release-grade to check.
  pin_check "library version/release-grade" \
    "(no build or release record)" "record for $VERSION"
fi
if [ "$lib_identity_checked" != 1 ]; then
  if [ "$ALLOW_UNPINNED" = 1 ]; then
    echo "warning: libconcord.so identity unchecked (no build record, --expected-lib-sha256, or --release-record-in) (--allow-unpinned)" >&2
  else
    fail "libconcord.so identity unchecked: no build record at $BUILD_RECORD and no --expected-lib-sha256/--release-record-in; refusing to sign an unverified library (rebuild with build-libconcord.sh)"
  fi
fi

if [ "$CHECK_SOURCE_ONLY" = 1 ]; then
  if [ -n "$PIN_OVERRIDES" ]; then
    echo "source and library-record checks passed for $VERSION (NOT full-pin: pin-overrides: $PIN_OVERRIDES; signing would be release-grade: no; nothing signed)"
  elif [ "$GRADE_OK" != 1 ]; then
    echo "source and library-record checks passed for $VERSION (source/record pins at built-in defaults, no --allow-*; but NOT release-grade: a host/tool downgrade already applies, see above; nothing signed)"
  else
    echo "source and library-record checks passed for $VERSION (source/record pins at built-in defaults, no --allow-*; release-grade itself is not determined by a check-only run; nothing signed)"
  fi
  echo "not checked by --check-source-only: official APK, tsnet, toolchain, certificate, signing"
  exit 0
fi

# --- Toolchain binary hashes ------------------------------------------------
check_binary_hash zipalign "$BUILD_TOOLS/zipalign" "$EXPECTED_ZIPALIGN_SHA256"; ZIPALIGN_SHA256="$CHECKED_SHA256"
check_binary_hash aapt2 "$BUILD_TOOLS/aapt2" "$EXPECTED_AAPT2_SHA256"; AAPT2_SHA256="$CHECKED_SHA256"
check_binary_hash apksigner "$BUILD_TOOLS/apksigner" "$EXPECTED_APKSIGNER_WRAPPER_SHA256"; APKSIGNER_WRAPPER_SHA256="$CHECKED_SHA256"
if [ -f "$BUILD_TOOLS/lib/apksigner.jar" ]; then
  check_binary_hash apksigner.jar "$BUILD_TOOLS/lib/apksigner.jar" "$EXPECTED_APKSIGNER_JAR_SHA256"; APKSIGNER_JAR_SHA256="$CHECKED_SHA256"
elif [ "$ALLOW_TOOLCHAIN_MISMATCH" = 1 ]; then
  APKSIGNER_JAR_SHA256="unrecorded"
  GRADE_OK=0
  echo "warning: $BUILD_TOOLS/lib/apksigner.jar not found; apksigner jar hash unrecorded (--allow-toolchain-mismatch)" >&2
else
  fail "$BUILD_TOOLS/lib/apksigner.jar not found; cannot assert the apksigner jar hash (wrong build-tools layout?)"
fi
check_binary_hash llvm-readelf "$READELF" "$EXPECTED_READELF_SHA256"; READELF_SHA256="$CHECKED_SHA256"
# Java/zip/unzip: version-asserted where a pin exists (JDK 21),
# hashes recorded and grade-checked against the observations
# (python3/git were resolved, hashed and grade-checked before
# the source check).
JAVA_BIN="$(tool_path java)"
[ -n "$JAVA_BIN" ] || fail "java not on PATH (set JAVA_HOME or install JDK 21)"
JAVA_VERSION_LINE="$("$JAVA_BIN" -version 2>&1 | head -1)"
JAVA_MAJOR="$(printf '%s' "$JAVA_VERSION_LINE" | sed -n 's/.*version "\([0-9]*\).*/\1/p')"
if [ "$JAVA_MAJOR" != 21 ]; then
  if [ "$ALLOW_TOOLCHAIN_MISMATCH" = 1 ]; then
    echo "warning: java major version is '${JAVA_MAJOR:-unknown}' ($JAVA_VERSION_LINE), expected 21 (--allow-toolchain-mismatch)" >&2
  else
    fail "java major version is '${JAVA_MAJOR:-unknown}' ($JAVA_VERSION_LINE), expected 21 (JDK 21; set JAVA_HOME)"
  fi
fi
record_tool_hash() { # path-or-empty
  if [ -n "$1" ] && [ -f "$1" ]; then sha256_of "$1"; else echo none; fi
}
JAVA_SHA256="$(record_tool_hash "$JAVA_BIN")"
ZIP_SHA256="$(record_tool_hash "$(tool_path zip)")"
UNZIP_SHA256="$(record_tool_hash "$(tool_path unzip)")"
grade_tool_hash java "$JAVA_SHA256" "$EXPECTED_JAVA_SHA256"
grade_tool_hash zip "$ZIP_SHA256" "$EXPECTED_ZIP_SHA256"
grade_tool_hash unzip "$UNZIP_SHA256" "$EXPECTED_UNZIP_SHA256"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/flclash-nowhere-swap.XXXXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# --- Pins -----------------------------------------------------------------
official_sha="$(sha256_of "$OFFICIAL_APK")"
pin_check "official APK" "$official_sha" "$EXPECTED_OFFICIAL_SHA256"
unzip -p "$OFFICIAL_APK" lib/arm64-v8a/libconcord.so > "$WORK/official-libconcord.so" \
  || fail "official APK has no lib/arm64-v8a/libconcord.so"
unzip -p "$OFFICIAL_APK" lib/arm64-v8a/libconcord_tsnet.so > "$WORK/official-tsnet.so" \
  || fail "official APK has no lib/arm64-v8a/libconcord_tsnet.so"
tsnet_sha="$(sha256_of "$WORK/official-tsnet.so")"
pin_check "libconcord_tsnet.so" "$tsnet_sha" "$EXPECTED_TSNET_SHA256"
echo "official APK sha256: $official_sha"
echo "tsnet sha256 (kept): $tsnet_sha"
echo "new libconcord.so sha256: $lib_sha"

# --- ELF assertions ---------------------------------------------------------
elf_header="$("$READELF" -h "$LIB")"
assert_elf() { # description extended-regex
  grep -Eq "$2" <<<"$elf_header" \
    || fail "ELF assertion failed for libconcord.so: $1 (expected: $2)"
}
assert_elf "ELF64" 'Class:[[:space:]]+ELF64'
assert_elf "little-endian" "Data:[[:space:]]+2's complement, little endian"
assert_elf "shared object" 'Type:[[:space:]]+DYN'
assert_elf "AArch64" 'Machine:[[:space:]]+AArch64'
# LOAD segment alignment >= 0x4000 (16 KiB page size) on every LOAD.
load_aligns="$("$READELF" -lW "$LIB" | awk '$1=="LOAD" {print $NF}')"
[ -n "$load_aligns" ] || fail "libconcord.so has no LOAD segments"
while IFS= read -r align; do
  [ -n "$align" ] || continue
  align_dec=$((align))
  [ "$align_dec" -ge 16384 ] \
    || fail "libconcord.so LOAD alignment $align is below 0x4000 (16 KiB pages)"
done <<EOF_ALIGN
$load_aligns
EOF_ALIGN
echo "ELF: ELF64 LE AArch64 DYN, LOAD alignments: $(printf '%s' "$load_aligns" | tr '\n' ' ')"
# GNU_RELRO segment: with BIND_NOW this is full RELRO.
"$READELF" -lW "$LIB" | awk '$1=="GNU_RELRO" {found=1} END {exit !found}' \
  || fail "libconcord.so has no GNU_RELRO segment"
# GNU_STACK must exist and be non-executable (official: RW).
"$READELF" -lW "$LIB" | awk '
  $1 == "GNU_STACK" { found = 1; if ($(NF - 1) ~ /E/) exec = 1 }
  END { exit !(found && !exec) }' \
  || fail "libconcord.so GNU_STACK is missing or executable"
dynamic="$("$READELF" -d "$LIB")"
official_dynamic="$("$READELF" -d "$WORK/official-libconcord.so")"
# Parse dynamic tags, not substrings: a library name or path
# containing e.g. TEXTREL must not trip or satisfy a check.
dynamic_tag_values() { # dynamic-text tag -> bracketed values, one per line
  printf '%s\n' "$1" | sed -n "s/.*($2)[^[]*\[\(.*\)\]/\1/p"
}
if grep -Eq '\(TEXTREL\)' <<<"$dynamic"; then
  fail "libconcord.so has TEXTREL (text relocations)"
fi
grep -Eq '\(FLAGS(_1)?\).*\b(BIND_NOW|NOW)\b' <<<"$dynamic" \
  || fail "libconcord.so is not BIND_NOW (full RELRO expected)"
# DT_RUNPATH/DT_RPATH would redirect NEEDED resolution to
# attacker-chosen directories; the official library has neither.
for tag in RUNPATH RPATH; do
  runpath_values="$(dynamic_tag_values "$dynamic" "$tag")"
  [ -z "$runpath_values" ] \
    || fail "libconcord.so has DT_$tag: $runpath_values"
done
soname="$(dynamic_tag_values "$dynamic" SONAME)"
official_soname="$(dynamic_tag_values "$official_dynamic" SONAME)"
[ "$soname" = "$official_soname" ] \
  || fail "libconcord.so SONAME is '${soname:-(none)}', official is '${official_soname:-(none)}'"
echo "ELF: GNU_RELRO present, GNU_STACK non-executable, BIND_NOW, no TEXTREL/RUNPATH/RPATH, SONAME '${soname:-(none)}' matches official"

# --- ABI check --------------------------------------------------------------
exports_of() {
  # Every defined dynamic symbol type, not just FUNC: an OBJECT
  # or IFUNC export is part of the ABI surface too. Only symbols
  # other code can actually bind to count as exports: Bind must
  # be GLOBAL or WEAK (a LOCAL defined symbol is not an export)
  # and Vis must not be HIDDEN. The official library's defined
  # exports are 9 FUNC GLOBAL DEFAULT, so this loses nothing.
  # Symbol names may carry a version suffix (name@@VER); strip
  # it so the sets compare by name.
  "$READELF" --dyn-symbols -W "$1" \
    | awk '$7!="UND" && $8!="" && ($5=="GLOBAL" || $5=="WEAK") && $6!="HIDDEN" && ($4=="FUNC" || $4=="OBJECT" || $4=="IFUNC" || $4=="GNU_IFUNC" || $4=="COMMON" || $4=="TLS") {sub(/@.*/, "", $8); print $4, $8}' \
    | LC_ALL=C sort -u
}
exports_of "$LIB" > "$WORK/ours.exports"
exports_of "$WORK/official-libconcord.so" > "$WORK/official.exports"
missing="$(comm -23 "$WORK/official.exports" "$WORK/ours.exports")"
[ -z "$missing" ] || fail "new libconcord.so is missing official exports: $missing"
extra="$(comm -13 "$WORK/official.exports" "$WORK/ours.exports")"
EXTRA_EXPORTS=0
if [ -n "$extra" ]; then
  EXTRA_EXPORTS="$(printf '%s\n' "$extra" | wc -l | tr -d ' ')"
  echo "warning: new libconcord.so has $EXTRA_EXPORTS extra export(s): $extra" >&2
fi
needed="$(dynamic_tag_values "$dynamic" NEEDED)"
echo "NEEDED: $(printf '%s' "$needed" | tr '\n' ' ')"
while IFS= read -r dep; do
  [ -n "$dep" ] || continue
  case "$dep" in
    liblog.so|libdl.so|libm.so|libc.so) ;;
    *) fail "unexpected NEEDED library: $dep" ;;
  esac
done <<EOF_NEEDED
$needed
EOF_NEEDED

# --- Swap -------------------------------------------------------------------
cp "$OFFICIAL_APK" "$WORK/unsigned.apk"
# Delete only signature entries that exist; zip errors are not masked.
zipinfo -1 "$WORK/unsigned.apk" > "$WORK/entries.txt"
for pattern in 'META-INF/*.SF' 'META-INF/*.RSA' 'META-INF/*.DSA' 'META-INF/*.EC' 'META-INF/MANIFEST.MF'; do
  # shellcheck disable=SC2254
  if grep -q "^${pattern//\*/.*}$" "$WORK/entries.txt"; then
    zip -d "$WORK/unsigned.apk" "$pattern" >/dev/null
  fi
done
mkdir -p "$WORK/swap/lib/arm64-v8a"
cp "$LIB" "$WORK/swap/lib/arm64-v8a/libconcord.so"
chmod 644 "$WORK/swap/lib/arm64-v8a/libconcord.so"
# GNU touch -d @epoch, BSD touch -t; try GNU first.
if ! touch -d "@$SOURCE_DATE_EPOCH" "$WORK/swap/lib/arm64-v8a/libconcord.so" 2>/dev/null; then
  touch -t "$(date -r "$SOURCE_DATE_EPOCH" +%Y%m%d%H%M.%S)" \
    "$WORK/swap/lib/arm64-v8a/libconcord.so"
fi
(cd "$WORK/swap" && TZ=UTC zip -q -X "$WORK/unsigned.apk" lib/arm64-v8a/libconcord.so)

# -P 16 (not -p): page-align stored .so files to 16 KiB for
# 16 KiB-page kernels. The official APK stores .so entries
# deflated, so this is currently a no-op for them (verified:
# byte-identical output vs -p), but it keeps the package correct
# if upstream ever switches to stored native libraries.
"$BUILD_TOOLS/zipalign" -f -P 16 4 "$WORK/unsigned.apk" "$WORK/aligned.apk"
KEYSTORE_PASSWORD="$KS_PW" KEY_PASSWORD="$KEY_PW" \
  "$BUILD_TOOLS/apksigner" sign --ks "$KEYSTORE" --ks-key-alias "$KEY_ALIAS" \
  --ks-pass env:KEYSTORE_PASSWORD --key-pass env:KEY_PASSWORD \
  --v1-signing-enabled false --v2-signing-enabled true --v3-signing-enabled true \
  --v4-signing-enabled false \
  --min-sdk-version "$EXPECTED_MIN_SDK" \
  --out "$WORK/signed.apk" "$WORK/aligned.apk"

# --- Verify -----------------------------------------------------------------
"$BUILD_TOOLS/apksigner" verify --verbose --print-certs "$WORK/signed.apk" > "$WORK/verify.txt"
cat "$WORK/verify.txt"
cert_sha="$(sed -n 's/.*certificate SHA-256 digest: *//p' "$WORK/verify.txt" | head -1 | tr -d ': ' | tr 'A-F' 'a-f')"
[ -n "$cert_sha" ] || fail "could not read signer certificate digest from apksigner output"
# Certificate fingerprint is always asserted (default: published).
[ "$cert_sha" = "$EXPECTED_CERT_SHA256" ] \
  || fail "signer certificate SHA-256 is $cert_sha, expected $EXPECTED_CERT_SHA256 (wrong keystore?)"
assert_verify() { # description fixed-string
  grep -qF "$2" "$WORK/verify.txt" \
    || fail "apksigner verify assertion failed: $1 (expected: $2)"
}
assert_verify "v2 scheme" "Verified using v2 scheme (APK Signature Scheme v2): true"
assert_verify "v3 scheme" "Verified using v3 scheme (APK Signature Scheme v3): true"
assert_verify "no v1 scheme" "Verified using v1 scheme (JAR signing): false"
assert_verify "no v3.1 scheme" "Verified using v3.1 scheme (APK Signature Scheme v3.1): false"
assert_verify "no v4 scheme" "Verified using v4 scheme (APK Signature Scheme v4): false"
assert_verify "single signer" "Number of signers: 1"
[ ! -e "$WORK/signed.apk.idsig" ] \
  || fail "apksigner produced a v4 .idsig sidecar; v4 signing must stay off"
"$BUILD_TOOLS/zipalign" -c -P 16 4 "$WORK/signed.apk" \
  || fail "zipalign -c failed on the signed APK"

badging="$("$BUILD_TOOLS/aapt2" dump badging "$WORK/signed.apk")"
echo "$badging" | head -5
# Exact matches, not substrings: "native-code: 'arm64-v8a'
# 'x86_64'" must not pass an arm64-only assertion.
package_re="^package: name='$(printf '%s' "$EXPECTED_PACKAGE" | sed 's/\./\\./g')' versionCode='$EXPECTED_VERSION_CODE' versionName='$(printf '%s' "$FLCLASH_VERSION" | sed 's/\./\\./g')'([[:space:]]|$)"
grep -Eq "$package_re" <<<"$badging" \
  || fail "badging assertion failed: package/version (expected package '$EXPECTED_PACKAGE' versionCode '$EXPECTED_VERSION_CODE' versionName '$FLCLASH_VERSION')"
grep -Fxq "minSdkVersion:'$EXPECTED_MIN_SDK'" <<<"$badging" \
  || fail "badging assertion failed: minSdk (expected exactly minSdkVersion:'$EXPECTED_MIN_SDK')"
grep -Fxq "native-code: 'arm64-v8a'" <<<"$badging" \
  || fail "badging assertion failed: native-code (expected exactly: native-code: 'arm64-v8a')"

# Entry list and contents: per-entry SHA-256 identical to official
# except libconcord.so, whose hash must equal the verified library.
python3 -I - "$OFFICIAL_APK" "$WORK/signed.apk" "$lib_sha" <<'PYEOF'
import hashlib, sys, zipfile

def entries(path):
    zf = zipfile.ZipFile(path)
    infos = zf.infolist()
    names = [i.filename for i in infos]
    if len(names) != len(set(names)):
        sys.exit(f"{path}: duplicate zip entries: "
                 f"{sorted(n for n in set(names) if names.count(n) > 1)}")
    return names, zf.comment, {i.filename: (
        hashlib.sha256(zf.read(i.filename)).hexdigest(),
        i.compress_type, i.external_attr, i.create_system,
        i.date_time, i.extra, i.comment, i.internal_attr,
        i.flag_bits, i.create_version, i.extract_version)
        for i in infos}

official_order, official_comment, official = entries(sys.argv[1])
signed_order, signed_comment, signed = entries(sys.argv[2])
if official_order != signed_order:
    sys.exit("entry order differs from official APK")
if official_comment != signed_comment:
    sys.exit("archive comment differs from official APK")
if set(official) != set(signed):
    sys.exit(f"entry list differs: only-official={sorted(set(official)-set(signed))} "
             f"only-signed={sorted(set(signed)-set(official))}")
changed = [n for n in official if official[n][0] != signed[n][0]]
if changed != ["lib/arm64-v8a/libconcord.so"]:
    sys.exit(f"entries changed besides libconcord.so: {changed}")
if signed["lib/arm64-v8a/libconcord.so"][0] != sys.argv[3]:
    sys.exit("signed libconcord.so hash does not match the verified library")
# Metadata: every entry except the swapped library must match the
# official entry exactly (compression, attributes, creator,
# timestamp, extra fields, comment, flag bits, versions); the
# library keeps the official compression type, attributes,
# extra fields, comment and flag bits, with a SOURCE_DATE_EPOCH
# timestamp and the zip tool's create/extract versions by design.
for name in official:
    if name == "lib/arm64-v8a/libconcord.so":
        continue
    if official[name][1:] != signed[name][1:]:
        sys.exit(f"entry metadata differs for {name}: "
                 f"official={official[name][1:]} signed={signed[name][1:]}")
lib_official, lib_signed = official["lib/arm64-v8a/libconcord.so"], \
    signed["lib/arm64-v8a/libconcord.so"]
if lib_signed[1] != lib_official[1]:
    sys.exit("libconcord.so compression type differs from official")
if lib_signed[2] >> 16 != 0o100644:
    sys.exit(f"libconcord.so external attributes are "
             f"{oct(lib_signed[2] >> 16)}, expected 0o100644")
# extra/comment/internal_attr/flag_bits must still match.
if lib_signed[5:9] != lib_official[5:9]:
    sys.exit(f"libconcord.so extra/comment/internal-attr/flag-bits "
             f"differ: official={lib_official[5:9]} "
             f"signed={lib_signed[5:9]}")
print(f"entry check: {len(official)} entries in official order, "
      f"per-entry SHA-256 and metadata identical except "
      f"lib/arm64-v8a/libconcord.so (content, its SOURCE_DATE_EPOCH "
      f"timestamp, and zip create/extract versions)")
PYEOF

# --- Publish outputs -------------------------------------------------------
# Stage both files (fsynced temp files in their target
# directories), then publish the release record first and the
# APK second. Without --force, publishing hard-links, which
# fails atomically if the destination appeared since the
# existence check at the top (no check-then-overwrite TOCTOU);
# if the APK link loses that race, the just-published record is
# rolled back. A crash can leave a record without an APK, never
# an APK without its record. --force renames over both.
mkdir -p "$(dirname "$OUT")" "$(dirname "$RELEASE_RECORD")"
out_sha="$(sha256_of "$WORK/signed.apk")"
out_size="$(stat_size "$WORK/signed.apk")"
lib_size="$(stat_size "$LIB")"
RELEASE_GRADE=yes
[ -n "$ALLOW_FLAGS" ] && RELEASE_GRADE=no
[ -n "$PIN_OVERRIDES" ] && RELEASE_GRADE=no
[ "$GRADE_OK" = 1 ] || RELEASE_GRADE=no
[ "$BUILD_RELEASE_GRADE" = yes ] || RELEASE_GRADE=no
[ "$EXPECTED_CERT_SHA256" = "$PUBLISHED_CERT_SHA256" ] || RELEASE_GRADE=no
[ "$FORCE" = 1 ] && RELEASE_GRADE=no
[ "$PASSWORD_SOURCE" = file ] || RELEASE_GRADE=no
[ "$KEYSTORE_LOCATION" = in-tree-legacy ] && RELEASE_GRADE=no
APK_TMP="$(mktemp "$(dirname "$OUT")/.publish-apk.XXXXXXXX")"
cp "$WORK/signed.apk" "$APK_TMP"
chmod 644 "$APK_TMP"
fsync_path "$APK_TMP"
RELEASE_RECORD_TMP="$(mktemp "$(dirname "$RELEASE_RECORD")/.release-record.XXXXXXXX")"
{
  echo "flclash-nowhere release record"
  echo "version: $VERSION"
  echo "flclash: $FLCLASH_VERSION"
  echo "apk: $(basename "$OUT")"
  echo "apk-size: $out_size"
  echo "apk-sha256: $out_sha"
  echo "libconcord-size: $lib_size"
  echo "libconcord-sha256: $lib_sha"
  echo "official-apk: $(basename "$OFFICIAL_APK")"
  echo "official-apk-sha256: $official_sha"
  echo "libconcord-tsnet-sha256: $tsnet_sha"
  echo "signer-cert-sha256: $cert_sha"
  echo "concord-commit: $CONCORD_HEAD"
  echo "patch-file: $(basename "$PATCH_FILE")"
  echo "patch-sha256: ${PATCH_SHA256:-none}"
  echo "zipalign-sha256: $ZIPALIGN_SHA256"
  echo "aapt2-sha256: $AAPT2_SHA256"
  echo "apksigner-jar-sha256: $APKSIGNER_JAR_SHA256"
  echo "apksigner-wrapper-sha256: $APKSIGNER_WRAPPER_SHA256"
  echo "llvm-readelf-sha256: $READELF_SHA256"
  echo "extra-exports: $EXTRA_EXPORTS"
  echo "java-version: $JAVA_VERSION_LINE"
  echo "java-sha256: $JAVA_SHA256"
  echo "zip-sha256: $ZIP_SHA256"
  echo "unzip-sha256: $UNZIP_SHA256"
  echo "python3-sha256: $PYTHON3_SHA256"
  echo "git-sha256: $GIT_SHA256"
  echo "keystore-location: $KEYSTORE_LOCATION"
  echo "password-source: $PASSWORD_SOURCE"
  echo "ks-password-source: $KS_PASSWORD_SOURCE"
  echo "key-password-source: $KEY_PASSWORD_SOURCE"
  if [ "$FORCE" = 1 ]; then echo "force: yes"; else echo "force: no"; fi
  echo "expected-cert-sha256: $EXPECTED_CERT_SHA256"
  echo "build-release-grade: $BUILD_RELEASE_GRADE"
  echo "build-allow-flags: $BUILD_ALLOW_FLAGS"
  echo "build-pin-overrides: ${BUILD_PIN_OVERRIDES:-unknown}"
  echo "build-script-sha256: $BUILD_SCRIPT_SHA256"
  echo "swap-script-sha256: $SWAP_SCRIPT_SHA256"
  echo "ci-yml-sha256: $CI_YML_SHA256"
  echo "allow-flags: ${ALLOW_FLAGS:-none}"
  echo "pin-overrides: ${PIN_OVERRIDES:-none}"
  echo "env-overrides: $ENV_OVERRIDES"
  echo "neutralized-env: ${NEUTRALIZED_ENV:-none}"
  echo "path-sha256: $PATH_SHA256"
  echo "release-grade: $RELEASE_GRADE"
  echo "source-date-epoch: $SOURCE_DATE_EPOCH"
} > "$RELEASE_RECORD_TMP"
chmod 644 "$RELEASE_RECORD_TMP"
fsync_path "$RELEASE_RECORD_TMP"
if ! publish_staged "$RELEASE_RECORD_TMP" "$RELEASE_RECORD" "$FORCE"; then
  rm -f "$APK_TMP"
  fail "release record appeared during signing: $RELEASE_RECORD (use --force to overwrite)"
fi
if ! publish_staged "$APK_TMP" "$OUT" "$FORCE"; then
  if [ "$FORCE" != 1 ]; then
    # Roll back the record we just published so no record
    # describes an APK that was never published.
    rm -f "$RELEASE_RECORD"
  fi
  fail "output APK appeared during signing: $OUT (use --force to overwrite)"
fi
cat "$RELEASE_RECORD"
echo "wrote $OUT and $RELEASE_RECORD"
