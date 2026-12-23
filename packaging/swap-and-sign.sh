#!/bin/bash
# Swap libconcord.so in the official FlClash arm64 APK, zipalign, re-sign.
#
# Defaults reproduce the nowhere10 release package in this repository's
# layout. Keep the keystore and its password outside the repository
# (the default keystore path is ~/.config/flclash-nowhere/, with the
# legacy in-tree packaging/flclash-nowhere.keystore only as a warned
# fallback) and the password in a 600-permission file -- the script
# refuses a group/other-readable password file -- never on the
# command line or in shell history:
#   KEYSTORE_PASSWORD_FILE=$HOME/.config/flclash-nowhere/keystore-password \
#     packaging/swap-and-sign.sh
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
#     LOAD alignment >= 0x4000 (16 KiB pages), no TEXTREL, BIND_NOW,
#     exports covering the official export set, and NEEDED entries
#     that are system libraries only;
#   * badging: package, versionName, versionCode, minSdk, native-code;
#   * after signing: exactly one signer, v2+v3 schemes verified and
#     v1 absent, certificate fingerprint as above, zipalign -c passes;
#     the entry list matches the official APK and every entry except
#     lib/arm64-v8a/libconcord.so is byte-identical (per-entry SHA-256
#     of the decompressed contents, not just CRC) with identical
#     compression type, external attributes and timestamps; the
#     swapped entry keeps the official compression type and 0644
#     attributes (its timestamp is SOURCE_DATE_EPOCH by design);
#   * the library being signed is the one the build produced: its
#     SHA-256 must match the build record build-libconcord.sh wrote
#     next to it (libconcord.build.txt), an explicit
#     --expected-lib-sha256, or a previous release record passed with
#     --release-record-in, and the build record's version must equal
#     the --version being signed (a build record with no version, or
#     --expected-lib-sha256 with no record at all so no version can
#     be checked, fails). A build record that says release-grade: no
#     (the build used an --allow-* or a cargo-home config) is refused
#     unless --allow-unpinned. This catches signing a stale or wrong
#     library by accident; it is not provenance. The build record is
#     unsigned plain text, so anyone who can write the record (and
#     holds the keystore) can sign an arbitrary .so -- the checks
#     make that a deliberate act, not an accident, and
#     --allow-unpinned downgrades them to warnings for experiments.
#     The release record states allow-flags, env-overrides,
#     neutralized-env and release-grade for the signing run itself;
#   * the Concord tree is at the pinned baseline commit with the
#     integration patch applied exactly and nothing else changed --
#     including ignored files anywhere in the tree (build-output
#     whitelist only), skip-worktree/assume-unchanged flags, replace
#     refs, grafts, .git/info/exclude, dangerous .git/config keys and
#     ancestor .cargo/config; a missing patch file fails rather than
#     downgrading to marker files -- and the tsnet pin recorded at
#     build time agrees with --expected-tsnet-sha256 here (the two
#     pins cannot silently contradict each other);
#   * toolchain binaries (zipalign/aapt2/apksigner.jar/llvm-readelf)
#     match the recorded linux-x86_64 hashes (observed values, see
#     build-libconcord.sh header for what that does and does not prove);
# Inherited environment that could inject code into java/python3/
# zip/git (JAVA_TOOL_OPTIONS, PYTHONPATH, ZIPOPT, GIT_DIR,
# LD_PRELOAD, ...) is unset before anything runs and the names
# present are recorded. The output APK and release record are never
# overwritten unless --force is given (a dangling symlink counts as
# existing), and both are published by atomic rename from a temp
# file in the same directory.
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
# Inherited environment that could redirect the build or the
# signing tools (RUSTC_WRAPPER, JAVA_TOOL_OPTIONS, PYTHONPATH,
# GIT_DIR, LD_PRELOAD, ...) is unset before anything runs; the
# names that were present are recorded in the build/release
# record (neutralized-env), never their values.
fail() { echo "error: $*" >&2; exit 1; }
sha256_of() { sha256sum "$1" | awk '{print $1}'; }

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
  sha256sum awk sed grep stat mktemp cp mv rm mkdir chmod touch \
  readlink comm sort head cat ls dirname basename uname tr date \
  cmake ninja make cc c++ clang 2>/dev/null || true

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
# "; ". Values are single-line checked; callers must only pass
# non-secret pin/parameter variables, never passwords.
env_overrides_record() {
  local name out=""
  for name in "$@"; do
    if [ -n "${!name+x}" ]; then
      require_single_line "environment variable $name" "${!name}"
      out="${out:+$out; }$name=${!name}"
    fi
  done
  printf '%s' "${out:-none}"
}
stat_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
stat_size() { stat -c %s "$1" 2>/dev/null || stat -f %z "$1"; }
stat_owner() { stat -c %u "$1" 2>/dev/null || stat -f %u "$1"; }
# Copy src to dst atomically: write a temp file in dst's directory
# and rename over dst, so a crash or a dangling symlink at dst can
# never leave a truncated output or write through the symlink.
atomic_copy() { # src dst
  local tmp
  tmp="$(mktemp "$(dirname "$2")/.atomic-copy.XXXXXXXX")"
  cp "$1" "$tmp"
  mv -f "$tmp" "$2"
}

verify_tree_matches_patch() { # concord-dir patch-file
  python3 -I - "$1" "$2" <<'PYEOF'
import os, re, subprocess, sys

tree, patch = sys.argv[1], sys.argv[2]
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
GIT = ["git",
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

# Dangerous keys in the tree's own config, parsed directly so an
# include.path cannot pull in a second file while we inspect it.
DENY_EXACT = {
    "core.fsmonitor", "core.hookspath", "core.excludesfile",
    "core.attributesfile", "core.pager", "core.editor", "core.sshcommand",
    "core.gitproxy", "core.askpass", "core.worktree",
    "core.alternateobjectdirectories", "include.path",
    "sequence.editor", "protocol.allow", "transfer.hideRefs".lower(),
}
DENY_PREFIX = ("includeif.", "filter.", "credential.", "alias.",
               "pager.", "extensions.", "protocol.")
DENY_SUFFIX = (".command", ".textconv", ".driver", ".update")
for base in {git_dir, common_dir}:
    for name in ("config", "config.worktree"):
        path = os.path.join(base, name)
        if not os.path.isfile(path):
            continue
        # Parse the file directly instead of `git config --list`:
        # reading it must not follow include.path, and key names
        # are all the denylist needs. Section and key names are
        # case-insensitive; subsection names are not.
        section = ""
        entries = []
        with open(path, "rb") as fh:
            for raw_line in fh.read().splitlines():
                line = raw_line.decode("utf-8", "surrogateescape").strip()
                if not line or line[0] in "#;":
                    continue
                if line.startswith("["):
                    m = re.match(r'\[([A-Za-z0-9.-]+)(?:[ \t]+"((?:[^"\\]|\\.)*)")?\]', line)
                    if m:
                        section = m.group(1).lower()
                        if m.group(2) is not None:
                            section += "." + m.group(2)
                    continue
                m = re.match(r"([A-Za-z][A-Za-z0-9-]*)[ \t]*(?:=(.*))?$", line)
                if m and section:
                    # None (bare key, no '=') is git-true; an
                    # explicit empty value is git-false. Keep the
                    # distinction for the boolean checks below.
                    entries.append((f"{section}.{m.group(1).lower()}",
                                    None if m.group(2) is None
                                    else m.group(2).strip()))
        for key, value in entries:
            # Value-gated keys: actions/checkout writes
            # core.sparseCheckout=false + sparseCheckoutCone=true
            # into config.worktree (and extensions.worktreeConfig
            # into config) even for a full checkout. sparse=false
            # hides nothing and cone alone is inert while sparse
            # is off, so only a true-ish sparseCheckout fails
            # (the info/sparse-checkout file check above stays).
            # core.untrackedCache never fails: every git call here
            # runs with -c core.untrackedCache=false, so a cached
            # untracked listing cannot hide files from the check.
            # extensions.worktreeConfig=true is likewise inert --
            # it only makes git read config.worktree, whose keys
            # are checked here; other extensions.* still fail.
            lowered = "" if value is None else value.lower()
            trueish = value is None or lowered in (
                "true", "yes", "on", "1")
            if (key in DENY_EXACT
                    or (key.startswith(DENY_PREFIX)
                        and key not in ("extensions.worktreeconfig",
                                        # actions/checkout sets
                                        # protocol.version=2 for its
                                        # fetch; inert for the local
                                        # git calls here, unlike
                                        # protocol.allow (denied).
                                        "protocol.version"))
                    or (key.startswith(("diff.", "merge.", "submodule."))
                        and key.endswith(DENY_SUFFIX))
                    or (key == "core.sparsecheckout" and trueish)
                    or (key == "core.filemode"
                        and lowered in ("false", "no", "off", "0"))
                    or (key == "core.bare" and trueish)):
                problems.append(f"dangerous git config key in {path}: {key}")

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
for rec in records(git("ls-files", "-s", "-z")):
    meta, _, path = rec.partition(b"\t")
    mode = meta.split(b" ")[0]
    index_modes[path] = mode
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
print(f"source: worktree is exactly baseline + patch "
      f"({len(patch_paths)} paths; ignored files, index flags, "
      f"replace refs, git config and ancestor .cargo checked)")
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

VERSION="${NOWHERE_VERSION:-nowhere10}"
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
EXPECTED_OFFICIAL_SHA256="${EXPECTED_OFFICIAL_SHA256:-691d481b8d6737070501470db54590cee123d3730170466b35f1615f61a8d5ce}"
EXPECTED_TSNET_SHA256="${EXPECTED_TSNET_SHA256:-8fc72e13664da287fad68747ccacec9e9f5a172776429c6edaa9ea623f6b9a24}"
PUBLISHED_CERT_SHA256="d514eea48cbe056ac2339b6558037f14e47df9f7f06eca15cdcabfcc81814b6a"
EXPECTED_CERT_SHA256="${EXPECTED_CERT_SHA256:-$PUBLISHED_CERT_SHA256}"
EXPECTED_PACKAGE="${EXPECTED_PACKAGE:-com.follow.clash}"
EXPECTED_VERSION_CODE="${EXPECTED_VERSION_CODE:-2026124018}"
EXPECTED_MIN_SDK="${EXPECTED_MIN_SDK:-24}"
ALLOW_UNPINNED=0
CHECK_SOURCE_ONLY=0
ALLOW_TOOLCHAIN_MISMATCH=0
ALLOW_CARGO_HOME_CONFIG=0
FORCE=0
EXPECTED_LIB_SHA256="${EXPECTED_LIB_SHA256:-}"
RELEASE_RECORD_IN="${RELEASE_RECORD_IN:-}"
EXPECTED_CONCORD_COMMIT="${EXPECTED_CONCORD_COMMIT:-75f4014f32e149732979cf167485820199263400}"
PATCH_FILE="${PATCH_FILE:-}"
# Observed linux-x86_64 toolchain binary hashes (see header).
EXPECTED_ZIPALIGN_SHA256="${EXPECTED_ZIPALIGN_SHA256:-c5f559e946de5a9e7d58792181db20383b228877812136bc469d97ae00a43b0a}"
EXPECTED_AAPT2_SHA256="${EXPECTED_AAPT2_SHA256:-1a6a396b9cd071f7040071fdd108718cb98c3c9f4960044f373b288993d19eb7}"
EXPECTED_APKSIGNER_JAR_SHA256="${EXPECTED_APKSIGNER_JAR_SHA256:-3716d9311e55d2b0918a2fd9d54ba9e406c5f6abeea700b287f11259bc163dec}"
EXPECTED_READELF_SHA256="${EXPECTED_READELF_SHA256:-2a28d786027488ebd0e260efe59d15c5dedb939eacbae34a6a9065a3a2f6d054}"
RELEASE_RECORD="${RELEASE_RECORD:-}"
export SOURCE_DATE_EPOCH="${SOURCE_DATE_EPOCH:-315532800}"

usage() {
  cat <<'EOF'
Usage: swap-and-sign.sh [options]
  --version <nowhereN>        release label (default: nowhere10)
  --flclash-version <x.y.z>   official FlClash version (default: 0.9.7)
  --concord-dir <dir>         patched Concord tree (default: ../concord-097)
  --official-apk <path>       official arm64 APK (default: ./FlClash-0.9.7-android-arm64.apk)
  --lib <path>                built libconcord.so (default: <concord>/target/.../libconcord.so)
  --out <path>                output APK (default: ./FlClash-0.9.7-nowhere10-arm64.apk)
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
  --release-record-in <path>  previous release/build record whose
                              libconcord-sha256 the library must match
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
  --check-source-only         run the source-identity checks first, then
                              the library-record checks (including
                              build-record version and release-grade),
                              and exit; nothing is signed and no
                              password, keystore, official APK or
                              build-tools are checked. Cannot be
                              combined with any --allow-* (exit 2). If
                              the library is missing, the source result
                              is reported and the exit code is 1.
  --release-record <path>     release record file (default: <out>.release.txt)
Password: prefer KEYSTORE_PASSWORD_FILE (600-permission file -- a
group/other-readable or foreign-owned password file is refused --
first line;
and KEY_PASSWORD_FILE if different) so the password stays out of shell
history. KEYSTORE_PASSWORD / KEY_PASSWORD environment variables are also
accepted. Either way the password is unset from this script's environment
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
record_value() { # file key -> value of first "key: value" line, or empty
  sed -n "s/^$2: *//p" "$1" 2>/dev/null | head -1 | tr -d '\r'
}
record_key_count() { # file key -> number of "key:" lines
  grep -c "^$2:" "$1" 2>/dev/null || true
}
check_binary_hash() { # name path expected
  local actual
  actual="$(sha256_of "$2")"
  echo "toolchain binary: $1 sha256 $actual" >&2
  if [ "$3" = none ]; then
    echo "warning: $1 hash check skipped (expected=none)" >&2
  elif [ "$(uname -s)-$(uname -m)" != Linux-x86_64 ]; then
    echo "note: $1 hash recorded only; pinned values are linux-x86_64" >&2
  elif [ "$actual" != "$3" ]; then
    if [ "$ALLOW_TOOLCHAIN_MISMATCH" = 1 ]; then
      echo "warning: $1 binary SHA-256 is $actual, expected $3 (--allow-toolchain-mismatch)" >&2
    else
      fail "$1 binary SHA-256 is $actual, expected $3 (toolchain changed?)"
    fi
  fi
  printf '%s' "$actual"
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
  *[!0-9.]*|*..*|.*|*.) fail "--flclash-version must look like x.y.z: '$FLCLASH_VERSION'" ;;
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
case "$KEY_ALIAS" in
  *[!A-Za-z0-9._-]*|'') fail "--alias has unexpected characters: '$KEY_ALIAS'" ;;
esac
is_lower_hex "$EXPECTED_CONCORD_COMMIT" 40 \
  || fail "--expected-concord-commit must be 40 lowercase hex: '$EXPECTED_CONCORD_COMMIT'"
for pin in "$EXPECTED_OFFICIAL_SHA256" "$EXPECTED_TSNET_SHA256" \
           "$EXPECTED_ZIPALIGN_SHA256" "$EXPECTED_AAPT2_SHA256" \
           "$EXPECTED_APKSIGNER_JAR_SHA256" "$EXPECTED_READELF_SHA256"; do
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
  EXPECTED_APKSIGNER_JAR_SHA256 EXPECTED_READELF_SHA256 RELEASE_RECORD \
  SOURCE_DATE_EPOCH JAVA_HOME CARGO_HOME)"
PATH_SHA256="$(printf '%s' "$PATH" | sha256sum | awk '{print $1}')"

[ -d "$CONCORD_DIR" ] && CONCORD_DIR="$(cd "$CONCORD_DIR" && pwd -P)"
[ -n "$LIB" ] || LIB="$CONCORD_DIR/target/aarch64-linux-android/release/libconcord.so"
require_single_line "--lib" "$LIB"
# Library existence is checked after the source-identity checks, so
# --check-source-only reports the source result even when no library
# has been built yet (and then exits 1: library checks did not run).
LIB_PRESENT=0
[ -f "$LIB" ] && LIB_PRESENT=1
command -v python3 >/dev/null || fail "python3 not on PATH (used for entry comparison and the tree check)"
if [ "$CHECK_SOURCE_ONLY" != 1 ]; then
  [ -f "$OFFICIAL_APK" ] || fail "official APK not found: $OFFICIAL_APK"
  [ -f "$KEYSTORE" ] || fail "keystore not found: $KEYSTORE (default: ~/.config/flclash-nowhere/flclash-nowhere.keystore; use --keystore or KEYSTORE_PATH)"
  if [ "$KEYSTORE_LOCATION" = in-tree-legacy ]; then
    echo "warning: using legacy in-tree keystore $KEYSTORE; move it to ~/.config/flclash-nowhere/ so it cannot be committed by accident" >&2
  fi
  ks_mode="$(stat_mode "$KEYSTORE")"
  if [ $((8#$ks_mode & 8#077)) -ne 0 ]; then
    echo "warning: keystore $KEYSTORE is group/other-accessible (mode $ks_mode); chmod 600 it" >&2
  fi
  command -v zip >/dev/null || fail "zip not on PATH"
  command -v unzip >/dev/null || fail "unzip not on PATH"
  for tool in zipalign apksigner aapt2; do
    [ -x "$BUILD_TOOLS/$tool" ] || fail "$tool not found in build-tools dir: $BUILD_TOOLS"
  done
fi
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)  HOST_TAG="linux-x86_64" ;;
  Darwin-x86_64) HOST_TAG="darwin-x86_64" ;;
  Darwin-arm64)  HOST_TAG="darwin-arm64" ;;
  *) fail "unsupported build host: $(uname -s)-$(uname -m)" ;;
esac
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
# it never appears in argv either.
KS_PW="${KEYSTORE_PASSWORD:-}"
KEY_PW="${KEY_PASSWORD:-}"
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
if [ -n "${KEYSTORE_PASSWORD_FILE:-}" ]; then
  check_password_file "$KEYSTORE_PASSWORD_FILE"
  IFS= read -r KS_PW < "$KEYSTORE_PASSWORD_FILE" || true
  KS_PW="$(printf '%s' "$KS_PW" | tr -d '\r')"
fi
if [ -n "${KEY_PASSWORD_FILE:-}" ]; then
  check_password_file "$KEY_PASSWORD_FILE"
  IFS= read -r KEY_PW < "$KEY_PASSWORD_FILE" || true
  KEY_PW="$(printf '%s' "$KEY_PW" | tr -d '\r')"
fi
unset KEYSTORE_PASSWORD KEY_PASSWORD KEYSTORE_PASSWORD_FILE KEY_PASSWORD_FILE
[ "$CHECK_SOURCE_ONLY" = 1 ] || [ -n "$KS_PW" ] || fail "set KEYSTORE_PASSWORD_FILE (preferred) or KEYSTORE_PASSWORD"
[ -n "$KEY_PW" ] || KEY_PW="$KS_PW"

# --- Output must not clobber anything -------------------------------------
[ -n "$RELEASE_RECORD" ] || RELEASE_RECORD="${OUT%.apk}.release.txt"
require_single_line "--release-record" "$RELEASE_RECORD"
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
    if ! SOURCE_CHECK_ALLOW_CARGO_HOME_CONFIG="$ALLOW_CARGO_HOME_CONFIG" \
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
    echo "source checks passed for $VERSION (full-pin; no --allow-* was used)"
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
if [ -n "$EXPECTED_LIB_SHA256" ]; then
  pin_check "libconcord.so (vs --expected-lib-sha256)" "$lib_sha" "$EXPECTED_LIB_SHA256"
  lib_identity_checked=1
fi
for record in "$RELEASE_RECORD_IN" "$BUILD_RECORD"; do
  if [ -z "$record" ] || [ ! -f "$record" ]; then
    continue
  fi
  # Duplicate keys make "first line wins" ambiguous; refuse them.
  for key in version libconcord-sha256 concord-commit patch-sha256 \
             libconcord-tsnet-sha256 release-grade allow-flags; do
    if [ "$(record_key_count "$record" "$key")" -gt 1 ]; then
      pin_check "duplicate '$key' lines in $(basename "$record")" "duplicate" "single"
    fi
  done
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
  # under another release's label. A previous release record passed
  # with --release-record-in may legitimately name an older label
  # (repackaging the same library), so only the build record next
  # to the library is held to the target version.
  rec_version="$(record_value "$record" version)"
  if [ -z "$rec_version" ]; then
    # An old record with no version line must not skip the version
    # check silently.
    pin_check "$(basename "$record") version" "(missing)" "$VERSION"
  elif [ "$rec_version" != "$VERSION" ]; then
    if [ "$record" = "$BUILD_RECORD" ]; then
      pin_check "build record version" "$rec_version" "$VERSION"
    else
      echo "warning: $(basename "$record") is for $rec_version, signing as $VERSION" >&2
    fi
  fi
  if [ "$record" = "$BUILD_RECORD" ]; then
    BUILD_RELEASE_GRADE="$(record_value "$record" release-grade)"
    BUILD_ALLOW_FLAGS="$(record_value "$record" allow-flags)"
    if [ "$BUILD_RELEASE_GRADE" != yes ]; then
      # Covers release-grade: no (build used an --allow-*) and a
      # missing line (old record: grade unknown).
      pin_check "build record release-grade" \
        "${BUILD_RELEASE_GRADE:-(missing)}" "yes"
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
  echo "source and library-record checks passed for $VERSION (full-pin; no --allow-* was used; nothing signed)"
  echo "not checked by --check-source-only: official APK, tsnet, toolchain, certificate, signing"
  exit 0
fi

# --- Toolchain binary hashes ------------------------------------------------
ZIPALIGN_SHA256="$(check_binary_hash zipalign "$BUILD_TOOLS/zipalign" "$EXPECTED_ZIPALIGN_SHA256")"
AAPT2_SHA256="$(check_binary_hash aapt2 "$BUILD_TOOLS/aapt2" "$EXPECTED_AAPT2_SHA256")"
if [ -f "$BUILD_TOOLS/lib/apksigner.jar" ]; then
  APKSIGNER_JAR_SHA256="$(check_binary_hash apksigner.jar "$BUILD_TOOLS/lib/apksigner.jar" "$EXPECTED_APKSIGNER_JAR_SHA256")"
else
  APKSIGNER_JAR_SHA256="unrecorded"
  echo "warning: $BUILD_TOOLS/lib/apksigner.jar not found; apksigner hash unrecorded" >&2
fi
READELF_SHA256="$(check_binary_hash llvm-readelf "$READELF" "$EXPECTED_READELF_SHA256")"
# Java/zip/python3/git: version-asserted where a pin exists (JDK 21),
# hashes recorded (no asserted pin) so a changed tool is visible.
JAVA_BIN="$(command -v java || true)"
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
ZIP_SHA256="$(record_tool_hash "$(command -v zip || true)")"
UNZIP_SHA256="$(record_tool_hash "$(command -v unzip || true)")"
PYTHON3_SHA256="$(record_tool_hash "$(command -v python3 || true)")"
GIT_SHA256="$(record_tool_hash "$(command -v git || true)")"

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
dynamic="$("$READELF" -d "$LIB")"
if grep -q TEXTREL <<<"$dynamic"; then
  fail "libconcord.so has TEXTREL (text relocations)"
fi
grep -q BIND_NOW <<<"$dynamic" \
  || fail "libconcord.so is not BIND_NOW (full RELRO expected)"

# --- ABI check --------------------------------------------------------------
exports_of() {
  "$READELF" --dyn-symbols -W "$1" \
    | awk '$4=="FUNC" && $7!="UND" {print $8}' | LC_ALL=C sort -u
}
exports_of "$LIB" > "$WORK/ours.exports"
exports_of "$WORK/official-libconcord.so" > "$WORK/official.exports"
missing="$(comm -23 "$WORK/official.exports" "$WORK/ours.exports")"
[ -z "$missing" ] || fail "new libconcord.so is missing official exports: $missing"
extra="$(comm -13 "$WORK/official.exports" "$WORK/ours.exports")"
[ -z "$extra" ] || echo "warning: new libconcord.so has extra exports: $extra" >&2
needed="$("$READELF" -d "$LIB" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')"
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
touch -d "@$SOURCE_DATE_EPOCH" "$WORK/swap/lib/arm64-v8a/libconcord.so"
(cd "$WORK/swap" && TZ=UTC zip -q -X "$WORK/unsigned.apk" lib/arm64-v8a/libconcord.so)

"$BUILD_TOOLS/zipalign" -f -p 4 "$WORK/unsigned.apk" "$WORK/aligned.apk"
KEYSTORE_PASSWORD="$KS_PW" KEY_PASSWORD="$KEY_PW" \
  "$BUILD_TOOLS/apksigner" sign --ks "$KEYSTORE" --ks-key-alias "$KEY_ALIAS" \
  --ks-pass env:KEYSTORE_PASSWORD --key-pass env:KEY_PASSWORD \
  --v1-signing-enabled false --v2-signing-enabled true --v3-signing-enabled true \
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
assert_verify "single signer" "Number of signers: 1"
"$BUILD_TOOLS/zipalign" -c -p 4 "$WORK/signed.apk" \
  || fail "zipalign -c failed on the signed APK"

badging="$("$BUILD_TOOLS/aapt2" dump badging "$WORK/signed.apk")"
echo "$badging" | head -5
assert_badging() { # description fixed-string
  grep -qF "$2" <<<"$badging" || fail "badging assertion failed: $1 (expected: $2)"
}
assert_badging "package/version" "package: name='$EXPECTED_PACKAGE' versionCode='$EXPECTED_VERSION_CODE' versionName='$FLCLASH_VERSION'"
assert_badging "minSdk" "minSdkVersion:'$EXPECTED_MIN_SDK'"
assert_badging "native-code" "native-code: 'arm64-v8a'"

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
    return {i.filename: (hashlib.sha256(zf.read(i.filename)).hexdigest(),
                         i.compress_type, i.external_attr,
                         i.create_system, i.date_time)
            for i in infos}

official = entries(sys.argv[1])
signed = entries(sys.argv[2])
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
# timestamp); the library keeps the official compression type and
# 0644 attributes, with a SOURCE_DATE_EPOCH timestamp by design.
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
print(f"entry check: {len(official)} entries, per-entry SHA-256 and "
      f"metadata identical except lib/arm64-v8a/libconcord.so "
      f"(content, and its SOURCE_DATE_EPOCH timestamp)")
PYEOF

# --- Publish outputs (atomic rename; never write through a symlink) -------
mkdir -p "$(dirname "$OUT")" "$(dirname "$RELEASE_RECORD")"
atomic_copy "$WORK/signed.apk" "$OUT"
out_sha="$(sha256_of "$OUT")"
out_size="$(stat_size "$OUT")"
lib_size="$(stat_size "$LIB")"
RELEASE_GRADE=yes
[ -n "$ALLOW_FLAGS" ] && RELEASE_GRADE=no
[ "$BUILD_RELEASE_GRADE" = yes ] || RELEASE_GRADE=no
[ "$EXPECTED_CERT_SHA256" = "$PUBLISHED_CERT_SHA256" ] || RELEASE_GRADE=no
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
  echo "llvm-readelf-sha256: $READELF_SHA256"
  echo "java-version: $JAVA_VERSION_LINE"
  echo "java-sha256: $JAVA_SHA256"
  echo "zip-sha256: $ZIP_SHA256"
  echo "unzip-sha256: $UNZIP_SHA256"
  echo "python3-sha256: $PYTHON3_SHA256"
  echo "git-sha256: $GIT_SHA256"
  echo "keystore-location: $KEYSTORE_LOCATION"
  echo "expected-cert-sha256: $EXPECTED_CERT_SHA256"
  echo "build-release-grade: $BUILD_RELEASE_GRADE"
  echo "build-allow-flags: $BUILD_ALLOW_FLAGS"
  echo "allow-flags: ${ALLOW_FLAGS:-none}"
  echo "env-overrides: $ENV_OVERRIDES"
  echo "neutralized-env: ${NEUTRALIZED_ENV:-none}"
  echo "path-sha256: $PATH_SHA256"
  echo "release-grade: $RELEASE_GRADE"
  echo "source-date-epoch: $SOURCE_DATE_EPOCH"
} > "$RELEASE_RECORD_TMP"
mv -f "$RELEASE_RECORD_TMP" "$RELEASE_RECORD"
cat "$RELEASE_RECORD"
echo "wrote $OUT and $RELEASE_RECORD"
