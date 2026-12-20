#!/usr/bin/env bash
# Behaviour tests for home/cli/claude/plugin-sync.sh (the activation script that installs enabled plugins a Claude
# dir is missing, #218). Uses a stub `claude` that logs its arguments and CLAUDE_CONFIG_DIR; temp files only.
#   bash tests/claude-plugin-sync.sh          (needs bash, jq; `just test-claude-plugin-sync`)
# shellcheck disable=SC2016  # test helpers quote bash -c bodies on purpose
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${PLUGIN_SYNC:-$here/../home/cli/claude/plugin-sync.sh}"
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

home="$tmp/home"
mkdir -p "$home"
calls="$tmp/calls"
stub="$tmp/claude"
cat >"$stub" <<STUB
#!/usr/bin/env bash
printf '%s|%s\n' "\${CLAUDE_CONFIG_DIR-<unset>}" "\$*" >>"$calls"
STUB
chmod +x "$stub"
logs="$tmp/logs"

spec="$tmp/spec.json"
cat >"$spec" <<'JSON'
{
  "marketplaces": {"nwlnexus": {}, "olympus-private": {}},
  "enable": {"agent-harness@nwlnexus": true, "olympus-suite@olympus-private": true, "olympus-memory@olympus-private": true, "off@nwlnexus": false},
  "removeHookCommands": []
}
JSON

installed() { # dir, plugin ids...
  local dir="$1"
  shift
  mkdir -p "$dir/plugins"
  printf '%s\n' "$@" | jq -R . | jq -s '{version: 2, plugins: (map({key: ., value: []}) | from_entries)}' >"$dir/plugins/installed_plugins.json"
}
sync() { : >"$calls"; PLUGIN_SYNC_FOREGROUND=1 bash -euo pipefail "$script" "$@" 2>"$tmp/stderr"; }
has_call() { grep -qxF -- "$1" "$calls"; }
no_calls() { [ ! -s "$calls" ]; }

# 1. Nothing missing: no claude call at all.
acct="$home/.claude-personal"
installed "$acct" agent-harness@nwlnexus olympus-suite@olympus-private olympus-memory@olympus-private
sync "$spec" "$stub" "$logs" "$home" "$acct"
check "nothing missing: exit 0" [ $? -eq 0 ]
check "nothing missing: no claude call" no_calls

# 2. One plugin missing in an account dir: marketplace update, then install, with CLAUDE_CONFIG_DIR set.
installed "$acct" agent-harness@nwlnexus olympus-memory@olympus-private
sync "$spec" "$stub" "$logs" "$home" "$acct"
check "missing: exit 0" [ $? -eq 0 ]
check "missing: marketplace updated" has_call "$acct|plugin marketplace update olympus-private"
check "missing: plugin installed" has_call "$acct|plugin install olympus-suite@olympus-private"
check "missing: nothing else" [ "$(wc -l <"$calls")" -eq 2 ]
check "missing: update before install" [ "$(head -n1 "$calls")" = "$acct|plugin marketplace update olympus-private" ]
check "missing: disabled plugin not installed" bash -c '! grep -q "off@nwlnexus" "$1"' _ "$calls"
check "missing: log written" grep -q 'missing olympus-suite@olympus-private' "$logs/.claude-personal.log"

# 3. Default dir ~/.claude: CLAUDE_CONFIG_DIR stays unset.
def="$home/.claude"
installed "$def" agent-harness@nwlnexus
sync "$spec" "$stub" "$logs" "$home" "$def"
check "default dir: CLAUDE_CONFIG_DIR unset" has_call "<unset>|plugin install olympus-suite@olympus-private"
check "default dir: both plugins installed" has_call "<unset>|plugin install olympus-memory@olympus-private"
check "default dir: one update per marketplace" [ "$(grep -c 'marketplace update olympus-private' "$calls")" -eq 1 ]

# 4. No installed_plugins.json yet: every enabled plugin counts as missing.
fresh="$home/.claude-fresh"
mkdir -p "$fresh"
sync "$spec" "$stub" "$logs" "$home" "$fresh"
check "fresh dir: three installs" [ "$(grep -c 'plugin install' "$calls")" -eq 3 ]
check "fresh dir: both marketplaces updated" bash -c 'grep -q "update nwlnexus" "$1" && grep -q "update olympus-private" "$1"' _ "$calls"

# 5. claude not installed: warn, exit 0, no call.
sync "$spec" "$tmp/no-such-claude" "$logs" "$home" "$fresh"
check "no claude: exit 0" [ $? -eq 0 ]
check "no claude: warns" grep -q 'is not installed' "$tmp/stderr"
check "no claude: no call" no_calls

# 6. Bad spec: warn, exit 0, no call.
printf 'not json' >"$tmp/bad.json"
sync "$tmp/bad.json" "$stub" "$logs" "$home" "$fresh"
check "bad spec: exit 0" [ $? -eq 0 ]
check "bad spec: warns" grep -q 'not a valid spec' "$tmp/stderr"
check "bad spec: no call" no_calls
printf '{"enable": []}' >"$tmp/bad2.json"
sync "$tmp/bad2.json" "$stub" "$logs" "$home" "$fresh"
check "enable not an object: warns" grep -q 'not a valid spec' "$tmp/stderr"

# 7. Spec with nothing enabled: silent, no call.
printf '{"marketplaces": {}}' >"$tmp/empty.json"
sync "$tmp/empty.json" "$stub" "$logs" "$home" "$fresh"
check "empty spec: exit 0, silent" [ $? -eq 0 ] && [ ! -s "$tmp/stderr" ]
check "empty spec: no call" no_calls

# 8. Unreadable installed_plugins.json: warn and skip that dir.
broken="$home/.claude-broken"
mkdir -p "$broken/plugins"
printf 'oops' >"$broken/plugins/installed_plugins.json"
sync "$spec" "$stub" "$logs" "$home" "$broken"
check "broken state: warns" grep -q 'cannot be read' "$tmp/stderr"
check "broken state: no call" no_calls

# 9. Failing claude: logged, still exit 0.
failing="$tmp/claude-fail"
printf '#!/usr/bin/env bash\nexit 1\n' >"$failing"
chmod +x "$failing"
sync "$spec" "$failing" "$logs" "$home" "$fresh"
check "failing claude: exit 0" [ $? -eq 0 ]
check "failing claude: failure logged" grep -q 'install agent-harness@nwlnexus failed' "$logs/.claude-fresh.log"

# 10. Background mode returns at once and still runs the sync.
slow="$tmp/claude-slow"
cat >"$slow" <<STUB
#!/usr/bin/env bash
sleep 1
printf '%s\n' "\$*" >>"$tmp/slow-calls"
STUB
chmod +x "$slow"
start=$(date +%s)
bash -euo pipefail "$script" "$spec" "$slow" "$logs" "$home" "$fresh" 2>/dev/null
check "background: returns before claude finishes" [ $(($(date +%s) - start)) -lt 2 ]
: >>"$tmp/slow-calls"
for _ in $(seq 1 100); do
  [ "$(wc -l <"$tmp/slow-calls")" -ge 5 ] && break
  sleep 0.1
done
check "background: sync completed" [ "$(wc -l <"$tmp/slow-calls")" -eq 5 ]

# 11. Usage error.
bash -euo pipefail "$script" "$spec" 2>/dev/null
check "usage: exit 2" [ $? -eq 2 ]

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
