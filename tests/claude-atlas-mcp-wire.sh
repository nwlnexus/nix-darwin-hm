#!/usr/bin/env bash
# Behaviour tests for home/cli/claude/atlas-mcp-wire.sh (the activation script that adds or removes the `atlas` MCP
# server in a Claude dir's .claude.json and the `mcp__atlas` allow rule in its settings.json; olympus-os W11).
# Runs on temp files only.
#   bash tests/claude-atlas-mcp-wire.sh        (needs bash, jq; `just test-claude-atlas-mcp-wire`)
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${ATLAS_MCP_WIRE:-$here/../home/cli/claude/atlas-mcp-wire.sh}"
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
wire() { bash -euo pipefail "$script" "$@"; }
jqe() { jq -e "$@" >/dev/null; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

entry="$tmp/entry.json"
printf '{"type":"stdio","command":"/usr/local/bin/atlas","args":["mcp","serve"]}\n' >"$entry"

# 1. enable on missing files: both created, .claude.json 0600
d="$tmp/a"
wire enable "$entry" "$d/.claude.json" "$d/settings.json" 2>/dev/null
check "enable creates .claude.json with the entry" jqe --slurpfile e "$entry" '.mcpServers.atlas == $e[0]' "$d/.claude.json"
check "new .claude.json is 0600" [ "$(mode "$d/.claude.json")" = 600 ]
check "enable creates settings.json with the rule" jqe '.permissions.allow == ["mcp__atlas"]' "$d/settings.json"

# 2. enable over existing content: other servers, rules and keys kept, no duplicate rule
d="$tmp/b"
mkdir -p "$d"
printf '{"oauthAccount":{"x":1},"mcpServers":{"gitnexus":{"type":"stdio","command":"/g","args":["mcp"]}}}\n' >"$d/.claude.json"
chmod 0644 "$d/.claude.json"
printf '{"model":"opus","permissions":{"allow":["Bash(ls)","mcp__atlas"],"deny":["Read(./.env)"]}}\n' >"$d/settings.json"
chmod 0640 "$d/settings.json"
wire enable "$entry" "$d/.claude.json" "$d/settings.json" 2>/dev/null
check "other servers and keys kept" jqe '.mcpServers.gitnexus.command == "/g" and .oauthAccount.x == 1' "$d/.claude.json"
check "atlas entry added" jqe --slurpfile e "$entry" '.mcpServers.atlas == $e[0]' "$d/.claude.json"
check ".claude.json made 0600" [ "$(mode "$d/.claude.json")" = 600 ]
check "no duplicate rule, others kept" jqe '.permissions.allow == ["Bash(ls)","mcp__atlas"] and .permissions.deny == ["Read(./.env)"] and .model == "opus"' "$d/settings.json"
check "settings.json mode kept" [ "$(mode "$d/settings.json")" = 640 ]

# 3. idempotent
before="$(cksum <"$d/.claude.json")$(cksum <"$d/settings.json")"
out="$(wire enable "$entry" "$d/.claude.json" "$d/settings.json" 2>&1)"
check "second enable prints nothing" [ -z "$out" ]
check "second enable changes nothing" [ "$before" = "$(cksum <"$d/.claude.json")$(cksum <"$d/settings.json")" ]

# 4. disable removes exactly our entry and the rule
wire disable "$entry" "$d/.claude.json" "$d/settings.json" 2>/dev/null
check "disable removes our entry" jqe '(.mcpServers | has("atlas") | not) and .mcpServers.gitnexus.command == "/g"' "$d/.claude.json"
check "disable removes the rule" jqe '.permissions.allow == ["Bash(ls)"]' "$d/settings.json"
out="$(wire disable "$entry" "$d/.claude.json" "$d/settings.json" 2>&1)"
check "second disable prints nothing" [ -z "$out" ]

# 5. a hand-made atlas entry survives disable
d="$tmp/c"
mkdir -p "$d"
printf '{"mcpServers":{"atlas":{"type":"stdio","command":"/opt/atlas","args":["mcp","serve","--debug"]}}}\n' >"$d/.claude.json"
before="$(cksum <"$d/.claude.json")"
wire disable "$entry" "$d/.claude.json" "$d/settings.json" 2>/dev/null
check "hand-made entry survives" [ "$before" = "$(cksum <"$d/.claude.json")" ]
check "disable does not create a missing settings.json" [ ! -e "$d/settings.json" ]

# 6. disable on missing files creates nothing
d="$tmp/d"
wire disable "$entry" "$d/.claude.json" "$d/settings.json" 2>/dev/null
check "disable creates nothing" [ ! -e "$d" ]

# 7. fail-soft: unparsable files and wrong shapes are left untouched, exit 0
d="$tmp/e"
mkdir -p "$d"
printf '{not json\n' >"$d/.claude.json"
printf '{"permissions":{"allow":"oops"}}\n' >"$d/settings.json"
b1="$(cksum <"$d/.claude.json")" b2="$(cksum <"$d/settings.json")"
wire enable "$entry" "$d/.claude.json" "$d/settings.json" 2>/dev/null
check "fail-soft exit 0" [ $? -eq 0 ]
check "broken .claude.json untouched" [ "$b1" = "$(cksum <"$d/.claude.json")" ]
check "wrong-shape settings.json untouched" [ "$b2" = "$(cksum <"$d/settings.json")" ]

# 8. argument errors exit 2
wire bogus "$entry" "$d/.claude.json" "$d/settings.json" 2>/dev/null
check "bad action exits 2" [ $? -eq 2 ]
wire enable "$entry" "$d/.claude.json" 2>/dev/null
check "odd file count exits 2" [ $? -eq 2 ]

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
