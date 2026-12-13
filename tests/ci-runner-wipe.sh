#!/usr/bin/env bash
# Behaviour tests for the home wipe of scripts/server/ci-runner-loop.sh (empty_dir / leftover_ok / not_runners) and
# its cron/at deny-list repair (ensure_denied): what macOS leaves in the runner's home and root cannot remove is kept
# and logged; anything a job could have written fails the wipe and is named (olympus-sdk #394, #1261).
# Temp files only; runs unprivileged, so a folder without write permission stands in for one macOS protects, and
# "the runner" is a uid (and groups) chosen per case. macOS ACLs cannot be made here: acl_allows is stubbed to read a
# marker, which tests that the wipe consults it for every entry; the real one parses `/bin/ls -le` on the Mac.
#   bash tests/ci-runner-wipe.sh            (needs bash, find; `just test-ci-runner-wipe`)
# shellcheck disable=SC2016,SC2015,SC2181  # bash -c bodies are quoted on purpose; ok never fails
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/../scripts/server/ci-runner-loop.sh"
tmp="$(mktemp -d)"
trap 'chmod -R u+rwx "$tmp" 2>/dev/null; rm -rf "$tmp"' EXIT
pass=0
fail=0
me=$(id -u)
mygid=$(id -g)
other=$((me + 4242))
othergid=$((mygid + 4242))

ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }
has() { case "$1" in *"$2"*) return 0 ;; esac; return 1; }

# loop_fns BODY ARGS...: run BODY with the loop's functions sourced (and acl_allows stubbed: an entry "allows"
# when a sibling marker <entry>.acl-allow exists).
loop_fns() {
  local body=$1
  shift
  CI_ORG=o CI_GROUP=g CI_LABELS=l CI_APP_ID_FILE=/x CI_INSTALLATION_ID_FILE=/x CI_PRIVATE_KEY_FILE=/x CI_USER=u \
    CI_WORK_DIR=/x CI_RUNNER_DIR=/x bash -c '
      source "$1"
      acl_allows() { [ -e "$1.acl-allow" ]; }
      shift
      '"$body" _ "$script" "$@"
}

# wipe_home HOME RUNNER_UID [RUNNER_GID...]: empty HOME as if RUNNER_UID were the runner user. Prints the log;
# exits with empty_dir's status.
wipe_home() {
  loop_fns 'h=$1; runner_uid=$2; shift 2; runner_gids=("$@"); empty_dir "$h" 2>&1' "$@"
}

# A folder root cannot remove: no write permission for its owner (us) here; TCC or sunlnk on a Mac.
stuck() { mkdir -p "$1" && printf x >"$1/f" && chmod 0555 "$1"; }

# 1. data-hub after the upgrade: containermanagerd's folders stay, are logged, the wipe passes.
h="$tmp/1/home"
mkdir -p "$h/Library/Caches" "$h/work"
stuck "$h/Library/ContainerManager"
stuck "$h/Library/Caches/com.apple.containermanagerd"
printf x >"$h/work/job-output"
out=$(wipe_home "$h" "$me")
rc=$?
[ "$rc" -eq 0 ] && ok "containermanagerd folders: wipe passes" || bad "containermanagerd folders: wipe passes ($out)"
has "$out" "left OS-protected or not the runner's:" && has "$out" "$h/Library/ContainerManager" &&
  has "$out" "$h/Library/Caches/com.apple.containermanagerd" && ok "kept folders are logged" ||
  bad "kept folders are logged ($out)"
[ ! -e "$h/work" ] && ok "everything else is removed" || bad "everything else is removed"

# 2. A folder macOS made as another user (root, a daemon), not writable by the runner: kept whatever its name.
h="$tmp/2/home"
stuck "$h/Library/Biome/streams"
out=$(wipe_home "$h" "$other" "$othergid")
rc=$?
[ "$rc" -eq 0 ] && ok "a tree that is not the runner's is kept" || bad "a tree that is not the runner's is kept ($out)"
has "$out" "left OS-protected or not the runner's: $h/Library" && ok "and logged" || bad "and logged ($out)"

# 3. The same tree owned by the runner (a job could have written it): the wipe fails and names the file.
h="$tmp/3/home"
stuck "$h/Library/Weird"
out=$(wipe_home "$h" "$me")
rc=$?
[ "$rc" -ne 0 ] && ok "a runner-owned leftover fails the wipe" || bad "a runner-owned leftover fails the wipe"
has "$out" "could not remove: $h/Library/Weird/f" && ok "the log names the file, not just Library" ||
  bad "the log names the file, not just Library ($out)"

# 4. Not the runner's but world-writable (a job could have written into it): fails.
h="$tmp/4/home"
mkdir -p "$h/Library/Open"
printf x >"$h/Library/Open/f"
chmod 0666 "$h/Library/Open/f"
chmod 0555 "$h/Library/Open"
out=$(wipe_home "$h" "$other" "$othergid")
[ $? -ne 0 ] && ok "a world-writable leftover fails the wipe" || bad "a world-writable leftover fails the wipe ($out)"

# 5. Group-writable for a group the runner is in: fails; the same entry without the group write bit is kept.
h="$tmp/5/home"
mkdir -p "$h/Library/Grp"
printf x >"$h/Library/Grp/f"
chmod 0664 "$h/Library/Grp/f"
chmod 0555 "$h/Library/Grp"
out=$(wipe_home "$h" "$other" "$othergid" "$mygid")
[ $? -ne 0 ] && ok "group-writable for a runner group fails" || bad "group-writable for a runner group fails ($out)"
chmod u+w "$h/Library/Grp" && chmod 0644 "$h/Library/Grp/f" && chmod 0555 "$h/Library/Grp"
out=$(wipe_home "$h" "$other" "$othergid" "$mygid")
[ $? -eq 0 ] && ok "not group-writable: kept" || bad "not group-writable: kept ($out)"

# 6. An allow ACL anywhere in a kept tree: fails (deny-only ACLs are the real acl_allows' business).
h="$tmp/6/home"
mkdir -p "$h/Library/Acl/sub"
printf x >"$h/Library/Acl/sub/f"
: >"$h/Library/Acl/sub/f.acl-allow"
chmod 0555 "$h/Library/Acl/sub" "$h/Library/Acl"
out=$(wipe_home "$h" "$other" "$othergid")
[ $? -ne 0 ] && ok "an allow ACL in the tree fails the wipe" || bad "an allow ACL in the tree fails the wipe ($out)"

# 7. A hard link to a file that is not the runner's (a job can link one into its home): fails.
h="$tmp/7/home"
mkdir -p "$h/Library/Links" "$tmp/7/root"
printf x >"$tmp/7/root/secret"
ln "$tmp/7/root/secret" "$h/Library/Links/link"
chmod 0555 "$h/Library/Links"
out=$(wipe_home "$h" "$other" "$othergid")
[ $? -ne 0 ] && has "$out" "$h/Library/Links/link" && ok "a hard link fails the wipe and is named" ||
  bad "a hard link fails the wipe and is named ($out)"

# 8. A hard link at the top of a DARWIN_USER_* style dir: fails too.
h="$tmp/8/T"
mkdir -p "$h" "$tmp/8/root"
printf x >"$tmp/8/root/secret"
ln "$tmp/8/root/secret" "$h/link"
chmod 0555 "$h"
out=$(wipe_home "$h" "$other" "$othergid")
[ $? -ne 0 ] && ok "a top-level hard link fails the wipe" || bad "a top-level hard link fails the wipe ($out)"

# 9. A runner-owned symlink left in a protected folder: fails (find does not follow it).
h="$tmp/9/home"
mkdir -p "$h/Library/Sym"
ln -s /etc/hosts "$h/Library/Sym/l"
chmod 0555 "$h/Library/Sym"
out=$(wipe_home "$h" "$me")
[ $? -ne 0 ] && has "$out" "$h/Library/Sym/l" && ok "a runner-owned symlink fails the wipe" ||
  bad "a runner-owned symlink fails the wipe ($out)"

# 10. A subtree the wipe cannot list (nothing proven): fails.
h="$tmp/10/home"
mkdir -p "$h/Library/Shut/inner"
printf x >"$h/Library/Shut/inner/f"
chmod 0000 "$h/Library/Shut/inner"
chmod 0555 "$h/Library/Shut"
out=$(wipe_home "$h" "$other" "$othergid")
[ $? -ne 0 ] && ok "an unreadable subtree fails the wipe" || bad "an unreadable subtree fails the wipe ($out)"

# 11. Protected folders next to a job's file the wipe could not remove: fails, names only the job's file.
h="$tmp/11/home"
mkdir -p "$h/Library"
stuck "$h/Library/ContainerManager"
stuck "$h/Library/Stash"
out=$(wipe_home "$h" "$me")
[ $? -ne 0 ] && ok "protected plus a job file still fails" || bad "protected plus a job file still fails"
has "$out" "could not remove: $h/Library/Stash/f" && ! has "$out" "could not remove: $h/Library/ContainerManager" &&
  ok "only the job file is refused" || bad "only the job file is refused ($out)"

# 12. An empty home: nothing logged, passes.
h="$tmp/12/home"
mkdir -p "$h"
out=$(wipe_home "$h" "$me")
[ $? -eq 0 ] && [ -z "$out" ] && ok "empty home: silent pass" || bad "empty home: silent pass ($out)"

# 13. Deny lists: an entry is added on a line of its own, also when the file lacks a final newline; present: untouched.
d="$tmp/13"
mkdir -p "$d"
printf 'nobody' >"$d/cron.deny"
out=$(loop_fns 'ensure_denied _ghrunner "$1" 2>&1' "$d/cron.deny")
[ $? -eq 0 ] && [ "$(cat "$d/cron.deny")" = $'nobody\n_ghrunner' ] && has "$out" "added _ghrunner" &&
  ok "deny entry added after a missing final newline" || bad "deny entry added after a missing final newline ($out)"
printf 'nobody\n' >"$d/at.deny"
loop_fns 'ensure_denied _ghrunner "$1"' "$d/at.deny" >/dev/null 2>&1
[ "$(cat "$d/at.deny")" = $'nobody\n_ghrunner' ] && ok "deny entry added to a file ending in a newline" ||
  bad "deny entry added to a file ending in a newline"
cp "$d/at.deny" "$d/before"
out=$(loop_fns 'ensure_denied _ghrunner "$1" 2>&1' "$d/at.deny")
[ $? -eq 0 ] && [ -z "$out" ] && cmp -s "$d/at.deny" "$d/before" && ok "present entry: file untouched" ||
  bad "present entry: file untouched ($out)"
printf 'x\n' >"$d/ro.deny" && chmod 0444 "$d/ro.deny"
out=$(loop_fns 'ensure_denied _ghrunner "$1" 2>&1' "$d/ro.deny")
[ $? -ne 0 ] && has "$out" "could not be added" && ok "an unfixable list fails" || bad "an unfixable list fails ($out)"

# 14. The real ACL text check (acl_text_allows) on macOS `ls -le` output: deny-only passes, any allow is refused,
# also inherited, with two-digit indexes and after many entries.
deny_only=$'drwx------+ 3 u staff 96 Dec  1 10:00 /x\n 0: group:everyone deny delete\n 1: group:everyone inherited deny delete'
inherited_allow=$'drwx------+ 3 u staff 96 Dec  1 10:00 /x\n 0: user:_ghrunner inherited allow add_file,add_subdirectory'
many=$'drwx------+ 3 u staff 96 Dec  1 10:00 /x'
for i in $(seq 0 11); do many+=$'\n '"$i"': group:everyone deny delete'; done
many+=$'\n 12: group:staff allow list'
loop_fns 'acl_text_allows "$1"' "$deny_only" && bad "deny-only ACL is not an allow" || ok "deny-only ACL is not an allow"
loop_fns 'acl_text_allows "$1"' "$inherited_allow" && ok "inherited allow is refused" || bad "inherited allow is refused"
loop_fns 'acl_text_allows "$1"' "$many" && ok "an allow after many entries is refused" ||
  bad "an allow after many entries is refused"
# acl_allows itself (not the stub) fails closed when the path cannot be listed.
out=$(CI_ORG=o CI_GROUP=g CI_LABELS=l CI_APP_ID_FILE=/x CI_INSTALLATION_ID_FILE=/x CI_PRIVATE_KEY_FILE=/x CI_USER=u \
  CI_WORK_DIR=/x CI_RUNNER_DIR=/x bash -c 'source "$1"; acl_allows "$2" && echo allows || echo none' _ "$script" "$tmp/no-such-path")
[ "$out" = allows ] && ok "an unlistable path counts as allowing" || bad "an unlistable path counts as allowing ($out)"

# 15. The Contacts placeholder (olympus-sdk#1275): an empty root-owned folder at
# ~/Library/Preferences/com.apple.AddressBook.plist that root cannot list or remove without Full Disk Access. Here an
# unlistable folder stands in for it and owner_mode_links is stubbed to what macOS stat reports (PH_STAT).
# wipe_home_ph STAT HOME RUNNER_UID: wipe_home with the stub.
wipe_home_ph() {
  local st=$1
  shift
  PH_STAT=$st loop_fns 'owner_mode_links() { printf "%s" "$PH_STAT"; }
    h=$1; runner_uid=$2; runner_gids=(); empty_dir "$h" 2>&1' "$@"
}
# placeholder DIR: an unlistable, unremovable folder at DIR (a file inside, mode 0000).
placeholder() { mkdir -p "$1" && printf x >"$1/f" && chmod 0000 "$1"; }
h="$tmp/15a/home"
placeholder "$h/Library/Preferences/com.apple.AddressBook.plist"
printf x >"$h/Library/Preferences/com.apple.contactsd.plist"
out=$(wipe_home_ph "root:wheel 755 2" "$h" "$me")
rc=$?
[ "$rc" -eq 0 ] && has "$out" "left OS-protected or not the runner's: $h/Library/Preferences" && ok "placeholder: kept and logged" ||
  bad "placeholder: kept and logged ($out)"
[ ! -e "$h/Library/Preferences/com.apple.contactsd.plist" ] && ok "placeholder: the rest of Preferences goes" ||
  bad "placeholder: the rest of Preferences goes"
out=$(wipe_home_ph "_ghrunner:_ghrunner 755 2" "$h" "$me")
[ $? -ne 0 ] && has "$out" "could not remove: $h/Library/Preferences/com.apple.AddressBook.plist" &&
  ok "placeholder owned by the runner: refused" || bad "placeholder owned by the runner: refused ($out)"
out=$(wipe_home_ph "root:wheel 755 3" "$h" "$me")
[ $? -ne 0 ] && ok "placeholder with an entry in it: refused" || bad "placeholder with an entry in it: refused ($out)"
out=$(wipe_home_ph "root:wheel 777 2" "$h" "$me")
[ $? -ne 0 ] && ok "placeholder writable by others: refused" || bad "placeholder writable by others: refused ($out)"
out=$(PH_STAT="root:wheel 755 2" loop_fns 'owner_mode_links() { printf "%s" "$PH_STAT"; }
  p=$1; acl_allows() { [ "$1" = "$p" ]; }; placeholder_ok "$p" && echo ok || echo refused' \
  "$h/Library/Preferences/com.apple.AddressBook.plist")
[ "$out" = refused ] && ok "placeholder with an allow ACL: refused" || bad "placeholder with an allow ACL: refused ($out)"
h="$tmp/15b/home"
placeholder "$h/Library/Preferences/com.apple.Other.plist"
out=$(wipe_home_ph "root:wheel 755 2" "$h" "$me")
[ $? -ne 0 ] && has "$out" "com.apple.Other.plist" && ok "the same folder under another name: refused" ||
  bad "the same folder under another name: refused ($out)"
h="$tmp/15c/home"
placeholder "$h/Library/Preferences/com.apple.AddressBook.plist"
stuck "$h/Library/Preferences/Stuck"
out=$(wipe_home_ph "root:wheel 755 2" "$h" "$me")
[ $? -ne 0 ] && has "$out" "$h/Library/Preferences/Stuck" && ok "placeholder does not cover a runner file beside it" ||
  bad "placeholder does not cover a runner file beside it ($out)"
chmod -R u+rwx "$tmp/15a" "$tmp/15b" "$tmp/15c" 2>/dev/null

# recycle_idle (olympus-sdk#1275): the idle recycle deregisters only a runner that GitHub reports not busy and that
# has no local Runner.Worker. API calls, the token and pkill are stubbed; calls are recorded in a file.
# Call as: GET_BODY=<json or empty for a failed GET> WORKER=yes|no CALLS=<file> recycle
recycle() {
  : >"$CALLS"
  loop_fns '
    installation_token() { echo tok; }
    job_running() { [ "$WORKER" = yes ]; }
    pkill() { :; }
    gh_api() { echo "$1 $2" >>"$CALLS"; case "$1" in GET) [ -n "$GET_BODY" ] && printf "%s" "$GET_BODY" || return 22 ;; DELETE) return 0 ;; esac; }
    recycle_idle 42 "$(id -u)" && echo RC=0 || echo RC=1
    cat "$CALLS"' 2>&1
}
out=$(GET_BODY='{"id":42,"busy":false}' WORKER=no CALLS="$tmp/recycle.calls" recycle)
has "$out" "RC=0" && has "$out" "DELETE /orgs/o/actions/runners/42" && ok "recycle: an idle runner (busy false) is deregistered" ||
  bad "recycle: an idle runner (busy false) is deregistered ($out)"
out=$(GET_BODY='{"id":42,"busy":true}' WORKER=no CALLS="$tmp/recycle.calls" recycle)
has "$out" "RC=1" && ! has "$out" "DELETE" && ok "recycle: a busy runner is left alone" ||
  bad "recycle: a busy runner is left alone ($out)"
out=$(GET_BODY='{"message":"Not Found"}' WORKER=no CALLS="$tmp/recycle.calls" recycle)
has "$out" "RC=1" && ! has "$out" "DELETE" && ok "recycle: no busy field (API error body) is not idle" ||
  bad "recycle: no busy field (API error body) is not idle ($out)"
out=$(GET_BODY='' WORKER=no CALLS="$tmp/recycle.calls" recycle)
has "$out" "RC=1" && ! has "$out" "DELETE" && ok "recycle: a failed GET deregisters nothing" ||
  bad "recycle: a failed GET deregisters nothing ($out)"
out=$(GET_BODY='{"id":42,"busy":false}' WORKER=yes CALLS="$tmp/recycle.calls" recycle)
has "$out" "RC=1" && ! has "$out" "DELETE" && ok "recycle: a local Runner.Worker blocks it" ||
  bad "recycle: a local Runner.Worker blocks it ($out)"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
