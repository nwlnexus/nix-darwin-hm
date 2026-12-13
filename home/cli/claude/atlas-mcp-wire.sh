# Add or take out atlas's read-only host tools (the stdio MCP server `atlas`, olympus-os W11) in Claude Code.
# Activation script for home/cli/claude/harness.nix (wrapped by writeShellApplication: bash, set -euo pipefail).
#
#   atlas-mcp-wire <enable|disable> <entry.json> <claude.json> <settings.json> [<claude.json> <settings.json>]...
#
# <entry.json> is the server entry this module owns ({type, command, args}). Per pair of files:
#   enable:  <claude.json> (user scope) gets .mcpServers.atlas = <entry>, created as {} (0600) when missing;
#            <settings.json> gets "mcp__atlas" in .permissions.allow when missing (never removed, never reordered).
#   disable: .mcpServers.atlas is deleted only when it equals <entry> exactly (a hand-made entry survives), and the
#            "mcp__atlas" allow rule is deleted when present. Missing files are left missing.
# Every other key is left as it was. Idempotent (a second run writes nothing), fail-soft (a file that cannot be
# parsed is reported and left untouched; the exit status is 0 unless the arguments are wrong). <claude.json> is
# written 0600; <settings.json> keeps its mode. Claude Code reads both at start: running sessions keep their old
# config until restarted.

warn() { printf 'atlas-mcp-wire: warning: %s\n' "$*" >&2; }
info() { printf 'atlas-mcp-wire: %s\n' "$*" >&2; }

if [ $# -lt 4 ] || [ $(($# % 2)) -ne 0 ] || { [ "$1" != enable ] && [ "$1" != disable ]; }; then
  echo "usage: atlas-mcp-wire <enable|disable> <entry.json> <claude.json> <settings.json> [<claude.json> <settings.json>]..." >&2
  exit 2
fi
action="$1" entry_file="$2"
shift 2
if ! entry=$(jq -ce 'if type == "object" then . else error("not an object") end' "$entry_file" 2>/dev/null); then
  warn "$entry_file is not a JSON object; nothing wired"
  exit 0
fi
rule=mcp__atlas

# shellcheck disable=SC2016  # jq programs are single-quoted on purpose
if [ "$action" = enable ]; then
  JQ_MCP='.mcpServers = ((.mcpServers // {}) | if type == "object" then . else error("mcpServers is not an object") end)
          | .mcpServers.atlas = $entry'
  JQ_ALLOW='.permissions = ((.permissions // {}) | if type == "object" then . else error("permissions is not an object") end)
          | .permissions.allow = ((.permissions.allow // [])
              | if type == "array" then . else error("permissions.allow is not an array") end
              | if any(.[]; . == $rule) then . else . + [$rule] end)'
else
  JQ_MCP='if (.mcpServers | type) == "object" and .mcpServers.atlas == $entry then del(.mcpServers.atlas) else . end'
  JQ_ALLOW='if (.permissions.allow | type) == "array" then .permissions.allow |= map(select(. != $rule)) else . end'
fi

wire_one() { # file, jq program, mode for a new file ("" = keep or 644)
  local file="$1" prog="$2" newmode="$3" src tmp mode
  if [ -e "$file" ] && [ ! -f "$file" ]; then
    warn "$file is not a regular file; skipped"
    return 0
  fi
  if [ ! -e "$file" ] && [ "$action" = disable ]; then
    return 0
  fi
  src="$file"
  if [ ! -e "$file" ]; then
    src=$(mktemp)
    printf '{}\n' >"$src"
  fi
  mkdir -p "$(dirname "$file")"
  tmp=$(mktemp "$(dirname "$file")/.atlas-mcp-wire.XXXXXX" 2>/dev/null) || tmp=$(mktemp)
  if ! jq --argjson entry "$entry" --arg rule "$rule" "$prog" "$src" >"$tmp" 2>"$tmp.err"; then
    warn "$file left untouched: $(head -n 1 "$tmp.err" 2>/dev/null)"
    rm -f "$tmp" "$tmp.err"
    [ "$src" = "$file" ] || rm -f "$src"
    return 0
  fi
  rm -f "$tmp.err"
  if [ -e "$file" ] && jq -e --slurpfile o "$file" '. == $o[0]' "$tmp" >/dev/null 2>&1; then
    rm -f "$tmp"
    return 0
  fi
  if [ -n "$newmode" ]; then
    mode="$newmode"
  elif [ -e "$file" ]; then
    mode=$(stat -c %a "$file" 2>/dev/null || stat -f %Lp "$file" 2>/dev/null || echo 644)
  else
    mode=644
  fi
  chmod "$mode" "$tmp"
  mv "$tmp" "$file"
  [ "$src" = "$file" ] || rm -f "$src"
  info "${action}d atlas in $file"
}

while [ $# -gt 0 ]; do
  wire_one "$1" "$JQ_MCP" 600 || warn "$1: atlas server not ${action}d"
  wire_one "$2" "$JQ_ALLOW" "" || warn "$2: allow rule not ${action}d"
  shift 2
done
