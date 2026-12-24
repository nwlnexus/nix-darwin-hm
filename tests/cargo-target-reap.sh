#!/usr/bin/env bash
# Behaviour tests for modules/rust/cargo-target-reap.sh (the Linux service pass that removes idle ad-hoc cargo
# target dirs, #217): an idle target dir goes; a live one, a cargo registry cache, another tool's cache dir and an
# untagged dir stay. Runs on temp dirs only.
#   bash tests/cargo-target-reap.sh           (needs bash, find, grep, touch -d; `just test-cargo-target-reap`)
# shellcheck disable=SC2016  # the bash -c body is quoted on purpose
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
# The service script is the shared library plus the script, joined as modules/rust/rust.nix joins them.
script="$tmp/cargo-target-reap"
cat "$here/../modules/rust/cargo-target-lib.sh" "$here/../modules/rust/cargo-target-reap.sh" >"$script"
pass=0
fail=0

ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }
check() { # name, command...
  local name="$1"
  shift
  if "$@"; then ok "$name"; else bad "$name"; fi
}
reap() { bash -euo pipefail "$script" "$@"; }
gone() { [ ! -e "$1" ]; }
kept() { [ -e "$1" ]; }

cargo_tag() { printf 'Signature: 8a477f597d28d172789f06886806bc55\n# This file is a cache directory tag created by cargo.\n' >"$1/CACHEDIR.TAG"; }
# target DIR: a cargo target dir as cargo lays it out.
target() {
  mkdir -p "$1/debug/deps"
  cargo_tag "$1"
  echo '{}' >"$1/.rustc_info.json"
  : >"$1/debug/.cargo-lock"
  echo x >"$1/debug/deps/liba.rlib"
}
age() { find "$1" -exec touch -d '20 days ago' {} +; }

root="$tmp/cache"
mkdir -p "$root"

target "$root/idle-target"
target "$root/issue/live-target"
target "$root/a/b/deep-idle"
# A target dir with no .rustc_info.json, lock one and two levels down (per-triple layout).
mkdir -p "$root/no-info/release" "$root/triple-only/x86_64-unknown-linux-gnu/debug"
cargo_tag "$root/no-info"
: >"$root/no-info/release/.cargo-lock"
cargo_tag "$root/triple-only"
: >"$root/triple-only/x86_64-unknown-linux-gnu/debug/.cargo-lock"
# CARGO_HOME under the cache root: cargo tags its registry and git caches with the same line.
mkdir -p "$root/spike/cargo/registry/cache" "$root/spike/cargo/git/db"
cargo_tag "$root/spike/cargo/registry"
cargo_tag "$root/spike/cargo/git"
echo x >"$root/spike/cargo/registry/cache/a.crate"
# Another tool's cache dir tag, and a dir with no tag at all.
mkdir -p "$root/other-tool/data" "$root/plain/debug"
printf 'Signature: 8a477f597d28d172789f06886806bc55\n# created by sometool\n' >"$root/other-tool/CACHEDIR.TAG"
echo '{}' >"$root/other-tool/.rustc_info.json"
echo x >"$root/plain/debug/liba.rlib"
echo '{}' >"$root/plain/.rustc_info.json"
# Deeper than the search goes.
target "$root/1/2/3/4/too-deep"

age "$root"
touch "$root/issue/live-target/debug/deps/liba.rlib"

out="$(reap "$root")"
rc=$?
check "exits 0" [ "$rc" -eq 0 ]
check "idle target dir removed" gone "$root/idle-target"
check "idle target dir three levels down removed" gone "$root/a/b/deep-idle"
check "target dir without .rustc_info.json removed (lock in release/)" gone "$root/no-info"
check "target dir with only a per-triple lock removed" gone "$root/triple-only"
check "target dir with a recent file kept" kept "$root/issue/live-target/debug/deps/liba.rlib"
check "cargo registry cache kept" kept "$root/spike/cargo/registry/cache/a.crate"
check "cargo git cache kept" kept "$root/spike/cargo/git/CACHEDIR.TAG"
check "another tool's tagged dir kept" kept "$root/other-tool/data"
check "untagged dir kept" kept "$root/plain/debug/liba.rlib"
check "dir below the search depth kept" kept "$root/1/2/3/4/too-deep/CACHEDIR.TAG"
check "the root itself kept" kept "$root"
check "log names what it removed" grep -q "removing idle cargo target dir $root/idle-target " <<<"$out"
check "log names what it kept" grep -q "keeping $root/issue/live-target " <<<"$out"

# Threshold from the environment: 30 days keeps a 20-day-old dir, 14 (default) removed it above.
target "$tmp/t30/target"
age "$tmp/t30"
CARGO_TARGET_REAP_DAYS=30 reap "$tmp/t30" >/dev/null
check "CARGO_TARGET_REAP_DAYS=30 keeps a 20-day-old dir" kept "$tmp/t30/target/CACHEDIR.TAG"
check "bad threshold exits 2 and removes nothing" bash -c 'CARGO_TARGET_REAP_DAYS=x bash -euo pipefail "$1" "$2" 2>/dev/null; [ $? -eq 2 ] && [ -e "$2/target" ]' _ "$script" "$tmp/t30"

# Default roots come from HOME; a missing root is skipped.
home="$tmp/home"
target "$home/.cache/stale"
target "$home/projects/.cache/cargo/target-old"
age "$home"
HOME="$home" reap >/dev/null
check "default root ~/.cache swept" gone "$home/.cache/stale"
check "default root ~/projects/.cache swept" gone "$home/projects/.cache/cargo/target-old"
check "missing root: exit 0" reap "$tmp/does-not-exist"
# A root that is itself a cargo target dir is left alone, with everything in it.
target "$tmp/rootistarget"
mkdir -p "$tmp/rootistarget/unrelated"
echo keep >"$tmp/rootistarget/unrelated/notes.txt"
age "$tmp/rootistarget"
reap "$tmp/rootistarget" >/dev/null
check "a root that is a target dir is not removed" kept "$tmp/rootistarget/unrelated/notes.txt"
reap "$tmp/rootistarget/" >/dev/null
check "same with a trailing slash on the root" kept "$tmp/rootistarget/CACHEDIR.TAG"
check "removal stays on one filesystem" grep -q -- 'rm -rf --one-file-system -- "\$dir"' "$script"
# A path with spaces.
target "$tmp/sp/my cache/idle one"
age "$tmp/sp"
reap "$tmp/sp/my cache" >/dev/null
check "paths with spaces handled" gone "$tmp/sp/my cache/idle one"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
