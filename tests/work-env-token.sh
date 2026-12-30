#!/usr/bin/env bash
# Behaviour tests for home/apps/work-env-token.sh (the activation script that puts the hand-placed work 1Password
# token into ~/projects/work/.env). Runs on temp files only, with made-up values.
#   bash tests/work-env-token.sh        (needs bash, jq, cmp, GNU stat; `just test-work-env-token`)
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${WORK_ENV_TOKEN:-$here/../home/apps/work-env-token.sh}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
pass=0
fail=0

ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; }
check() { # name, command...
  local name="$1"
  shift
  if "$@"; then ok "$name"; else bad "$name"; fi
}
lacks() { ! grep -q "$1" "$2"; }
jqe() { jq -e "$@" >/dev/null; } # filter file
mode() { stat -c %a "$1"; }

new="ops_new-Made_up123="
line="OP_SERVICE_ACCOUNT_TOKEN=\"$new\""
t="$tmp/cfg/1penv" e="$tmp/work/.env" m="$tmp/state/manifest.json" log="$tmp/log"
mkdir -p "$tmp/cfg" "$tmp/state"
sync() { bash -euo pipefail "$script" "$t" "$e" "$m" >>"$log" 2>&1; }

# 1. no token file: no env file is made, the switch goes on
check "missing token file: exit 0" sync
check "missing token file: no env file" [ ! -e "$e" ]
check "missing token file: warned" grep -q 'does not exist' "$log"

# 2. first write (trailing newline and CR in the token file are dropped)
printf '%s\r\n' "$new" >"$t"
chmod 0600 "$t"
check "first write: exit 0" sync
check "first write: exactly the key line" [ "$(cat "$e")" = "$line" ]
check "first write: mode 0600" [ "$(mode "$e")" = 600 ]

# 3. only our key is replaced, duplicates and export forms included; other lines stay
printf 'FOO=bar\nOP_SERVICE_ACCOUNT_TOKEN="ops_old"\n# note\nexport OP_SERVICE_ACCOUNT_TOKEN=ops_older\nMY_OP_SERVICE_ACCOUNT_TOKEN=keep\nLAST=1' >"$e"
chmod 0644 "$e"
sync
check "replace: file as expected" [ "$(cat "$e")" = "$(printf 'FOO=bar\n# note\nMY_OP_SERVICE_ACCOUNT_TOKEN=keep\nLAST=1\n%s' "$line")" ]
check "replace: mode tightened to 0600" [ "$(mode "$e")" = 600 ]
# shellcheck disable=SC1090  # a temp file
check "replace: a shell reads the new value" [ "$(. "$e" && printf %s "$OP_SERVICE_ACCOUNT_TOKEN")" = "$new" ]

# 4. idempotent
before="$(stat -c '%i %Y' "$e")"
sync
check "second run writes nothing" [ "$(stat -c '%i %Y' "$e")" = "$before" ]

# 5. anything but one raw token is refused and never reaches the sourced file
cp "$e" "$tmp/keep"
# shellcheck disable=SC2016  # literal on purpose
for v in '' 'not-a-token' 'ops_a"; touch pwned; "' 'ops_$(id)' $'ops_a\nops_b' 'OP_SERVICE_ACCOUNT_TOKEN=ops_a'; do
  printf '%s' "$v" >"$t"
  check "refused ($(printf %q "$v")): exit 0" sync
  check "refused ($(printf %q "$v")): env file untouched" cmp -s "$e" "$tmp/keep"
done

# 6. a token file open to others is restricted
printf '%s' "$new" >"$t"
chmod 0644 "$t"
sync
check "token file restricted to 0600" [ "$(mode "$t")" = 600 ]

# 7. a symlinked env file is left alone
mv "$e" "$tmp/target"
ln -s "$tmp/target" "$e"
printf 'ops_other' >"$t"
sync
check "symlink kept" [ -L "$e" ]
check "symlink target untouched" cmp -s "$tmp/target" "$tmp/keep"
rm "$e"

# 8. op-secrets forgets the file (its orphan cleanup would delete it) and keeps its other entries
printf '{"work-env": "%s", "personal-env": "/x"}\n' "$e" >"$m"
sync
check "manifest: work-env dropped, rest kept" jqe '. == {"personal-env": "/x"}' "$m"

# 9. nothing leaks
check "no token in the output" lacks 'ops_[a-zA-Z]' "$log"
check "no temp files left" [ -z "$(find "$tmp/work" "$tmp/state" -name '*.??????' ! -name manifest.json)" ]

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
