# Install the enabled plugins a Claude dir is missing (nix-darwin-hm#218).
# Activation script for home/cli/claude/harness.nix (wrapped by writeShellApplication: bash, set -euo pipefail).
#
#   plugin-sync <spec.json> <claude-bin> <log-dir> <home> <claude dir>...
#
# <spec.json> is the plugin-wire spec ({"marketplaces": {...}, "enable": {<plugin id>: true}, ...}). For each Claude
# dir (absolute path) it reads the installed plugins from <dir>/plugins/installed_plugins.json (`.plugins` keys) and
# lists the enabled ids that are missing. Claude Code fetches enabled plugins when it first clones a marketplace,
# but not a plugin added later to a marketplace it already has; this closes that gap.
#   - Nothing missing: no claude call at all (a switch stays offline and fast).
#   - Missing: `claude plugin marketplace update <marketplace>` for each marketplace involved, then
#     `claude plugin install <id>` for each missing id, with CLAUDE_CONFIG_DIR=<dir> (unset for <home>/.claude, the
#     default dir). Detached, output in <log-dir>/<dir name>.log, so the switch never waits on the network;
#     PLUGIN_SYNC_FOREGROUND=1 runs it inline (tests).
# Fail-soft: a bad spec, an unreadable installed_plugins.json or a missing claude binary is reported and skipped;
# the exit status is 0 unless the arguments are wrong. Plugin updates are left to marketplace autoUpdate.

warn() { printf 'plugin-sync: warning: %s\n' "$*" >&2; }
info() { printf 'plugin-sync: %s\n' "$*" >&2; }

if [ $# -lt 5 ]; then
  echo "usage: plugin-sync <spec.json> <claude-bin> <log-dir> <home> <claude dir>..." >&2
  exit 2
fi
spec_file="$1"
claude="$2"
log_dir="$3"
home="${4%/}"
shift 4

if ! enabled=$(jq -r 'if type == "object" and ((.enable // {}) | type) == "object"
    then (.enable // {}) | to_entries[] | select(.value == true) | .key
    else error("bad spec") end' "$spec_file" 2>/dev/null); then
  warn "$spec_file is not a valid spec; nothing synced"
  exit 0
fi
[ -n "$enabled" ] || exit 0

for dir in "$@"; do
  dir="${dir%/}"
  installed_file="$dir/plugins/installed_plugins.json"
  installed=""
  if [ -e "$installed_file" ]; then
    if ! installed=$(jq -r '.plugins // {} | keys[]' "$installed_file" 2>/dev/null); then
      warn "$installed_file cannot be read; skipped"
      continue
    fi
  fi

  missing=()
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    if ! printf '%s\n' "$installed" | grep -qxF -- "$id"; then
      missing+=("$id")
    fi
  done <<<"$enabled"
  [ "${#missing[@]}" -gt 0 ] || continue

  if [ ! -x "$claude" ]; then
    warn "$dir is missing ${missing[*]}, but $claude is not installed; skipped"
    continue
  fi

  marketplaces=$(printf '%s\n' "${missing[@]}" | sed -n 's/^[^@]*@//p' | sort -u)
  name=$(basename "$dir")
  mkdir -p "$log_dir"
  log="$log_dir/$name.log"
  info "$dir is missing ${missing[*]}; installing (log: $log)"

  run_sync() {
    if [ "$dir" = "$home/.claude" ]; then unset CLAUDE_CONFIG_DIR; else export CLAUDE_CONFIG_DIR="$dir"; fi
    printf '%s plugin-sync: missing %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${missing[*]}"
    while IFS= read -r m; do
      [ -n "$m" ] || continue
      timeout 300 "$claude" plugin marketplace update "$m" || printf 'plugin-sync: marketplace update %s failed\n' "$m"
    done <<<"$marketplaces"
    for id in "${missing[@]}"; do
      timeout 300 "$claude" plugin install "$id" || printf 'plugin-sync: install %s failed\n' "$id"
    done
  }

  if [ "${PLUGIN_SYNC_FOREGROUND:-}" = 1 ]; then
    (run_sync) >>"$log" 2>&1 || true
  else
    (run_sync) >>"$log" 2>&1 </dev/null &
    disown 2>/dev/null || true
  fi
done
exit 0
