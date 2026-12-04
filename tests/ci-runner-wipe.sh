#!/usr/bin/env bash
# Behaviour tests for the home wipe of scripts/server/ci-runner-loop.sh (empty_dir / leftover_ok / not_runners):
# what macOS leaves in the runner's home and root cannot remove is kept and logged, anything a job could have
# written fails the wipe and is named (olympus-sdk #394, #1261). Temp files only; runs unprivileged, so a folder
# without write permission stands in for one macOS protects, and "the runner" is a uid chosen per case.
#   bash tests/ci-runner-wipe.sh            (needs bash, find; `just test-ci-runner-wipe`)
# shellcheck disable=SC2016,SC2015  # bash -c bodies are quoted on purpose; ok never fails
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../scripts/server/ci-runner-loop.sh"
tmp="$(mktemp -d)"
trap 'chmod -R u+w "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
pass=0
fail=0
me=$(id -u)
other=$((me + 4242))

ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }

# wipe_home HOME RUNNER_UID: source the loop's functions and empty HOME as if RUNNER_UID were the runner user.
# Prints the log; exits with empty_dir's status.
wipe_home() {
  CI_ORG=o CI_GROUP=g CI_LABELS=l CI_APP_ID_FILE=/x CI_INSTALLATION_ID_FILE=/x CI_PRIVATE_KEY_FILE=/x CI_USER=u \
    CI_WORK_DIR=/x CI_RUNNER_DIR=/x bash -c '
      source "$1"
      runner_uid=$2
      runner_gids=()
      empty_dir "$3" 2>&1
    ' _ "$script" "$2" "$1"
}

# A folder root cannot remove: no write permission for its owner (us) here; TCC or sunlnk on a Mac.
stuck() { mkdir -p "$1" && printf x >"$1/f" && chmod 0555 "$1"; }

# 1. data-hub after the macOS 27 upgrade: containermanagerd's folders stay, are logged, the wipe passes.
h="$tmp/1/home"
mkdir -p "$h/Library/Caches" "$h/work"
stuck "$h/Library/ContainerManager"
stuck "$h/Library/Caches/com.apple.containermanagerd"
printf x >"$h/work/job-output"
out=$(wipe_home "$h" "$me")
rc=$?
[ "$rc" -eq 0 ] && ok "containermanagerd folders: wipe passes" || bad "containermanagerd folders: wipe passes ($out)"
case "$out" in *"left OS-protected or not the runner's:"*ContainerManager*com.apple.containermanagerd*) ok "kept folders are logged" ;;
*) bad "kept folders are logged ($out)" ;; esac
[ ! -e "$h/work" ] && ok "everything else is removed" || bad "everything else is removed"

# 2. A folder macOS made as another user (root, a daemon), not writable by the runner: kept whatever its name.
h="$tmp/2/home"
stuck "$h/Library/Biome/streams"
out=$(wipe_home "$h" "$other")
rc=$?
[ "$rc" -eq 0 ] && ok "a tree that is not the runner's is kept" || bad "a tree that is not the runner's is kept ($out)"
case "$out" in *"left OS-protected or not the runner's: $h/Library"*) ok "and logged" ;; *) bad "and logged ($out)" ;; esac

# 3. The same tree owned by the runner (a job could have written it): the wipe fails and names the file.
h="$tmp/3/home"
stuck "$h/Library/Weird"
out=$(wipe_home "$h" "$me")
rc=$?
[ "$rc" -ne 0 ] && ok "a runner-owned leftover fails the wipe" || bad "a runner-owned leftover fails the wipe"
case "$out" in *"could not remove: $h/Library/Weird/f"*) ok "the log names the file, not just Library" ;;
*) bad "the log names the file, not just Library ($out)" ;; esac

# 4. Not the runner's but world-writable (a job could have written into it): fails.
h="$tmp/4/home"
mkdir -p "$h/Library/Open"
printf x >"$h/Library/Open/f"
chmod 0666 "$h/Library/Open/f"
chmod 0555 "$h/Library/Open"
out=$(wipe_home "$h" "$other")
rc=$?
[ "$rc" -ne 0 ] && ok "a world-writable leftover fails the wipe" || bad "a world-writable leftover fails the wipe ($out)"

# 5. Protected folders next to a job's file the wipe could not remove: fails, names only the job's file.
h="$tmp/5/home"
mkdir -p "$h/Library"
stuck "$h/Library/ContainerManager"
stuck "$h/Library/Stash"
out=$(wipe_home "$h" "$me")
rc=$?
[ "$rc" -ne 0 ] && ok "protected plus a job file still fails" || bad "protected plus a job file still fails"
case "$out" in *"could not remove: $h/Library/Stash/f") ok "only the job file is refused" ;;
*) bad "only the job file is refused ($out)" ;; esac

# 6. An empty home: nothing logged, passes.
h="$tmp/6/home"
mkdir -p "$h"
out=$(wipe_home "$h" "$me")
rc=$?
[ "$rc" -eq 0 ] && [ -z "$out" ] && ok "empty home: silent pass" || bad "empty home: silent pass ($out)"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
