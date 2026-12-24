#!/usr/bin/env sh
# Keep the GitNexus index at HEAD without touching tracked files.
#
# Called from the repo's post-commit / post-merge / post-checkout / post-rewrite
# git hooks (husky, lefthook, pre-commit or plain core.hooksPath), so the index
# never reports "N commits behind" after ordinary git work.
#  - `--index-only`: never rewrites CLAUDE.md, AGENTS.md or .claude/skills,
#    so a re-index can't manufacture a commit.
#  - Detached background run: git returns immediately. gitnexus serialises
#    overlapping runs on its own lock, so back-to-back hooks are safe.
#  - No-op when gitnexus isn't installed or this clone was never indexed.
# Output: .gitnexus/refresh.log (the directory is self-ignored).
# Set GITNEXUS_HOOK=0 to skip.
[ "${GITNEXUS_HOOK:-1}" = "0" ] && exit 0
ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
META="$ROOT/.gitnexus/gitnexus.json"
[ -f "$META" ] || exit 0
command -v gitnexus >/dev/null 2>&1 || exit 0

HEAD=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null) || exit 0
LAST=$(sed -n 's/.*"lastCommit": *"\([0-9a-f]*\)".*/\1/p' "$META" | head -n 1)
[ "$HEAD" = "$LAST" ] && exit 0

# Integrity guard: gitnexus 1.6.12 pins @ladybugdb/core 0.18.3, whose incremental
# write can blank most node rows (empty id/name/filePath) while analyze still exits 0
# (upstream abhigyanpatwari/GitNexus#3818). The graph then silently loses its symbols
# and callers. It can also pair names with the ids of other symbols (seen in practice),
# and impact then answers for the wrong symbol. After each refresh, count blank File/Function rows and
# functions whose id does not contain their name; on any, rebuild with --force and count again. A healthy
# index has none. Drop this guard once the installed gitnexus ships LadybugDB >= 0.22.
(
  cd "$ROOT" || exit 0
  # shellcheck disable=SC2016 # the inner script expands its own variables
  nohup sh -c '
    count() {
      gitnexus cypher "$1" --repo "$PWD" 2>/dev/null | grep -o "| [0-9][0-9]* |" | tail -n 1 | tr -dc 0-9
    }
    damaged() {
      f=$(count "MATCH (n:File) WHERE coalesce(size(n.id),0)=0 OR coalesce(size(n.filePath),0)=0 RETURN count(n) AS blank")
      g=$(count "MATCH (n:Function) WHERE coalesce(size(n.id),0)=0 OR coalesce(size(n.name),0)=0 OR coalesce(size(n.filePath),0)=0 RETURN count(n) AS blank")
      m=$(count "MATCH (n:Function) WHERE NOT n.id CONTAINS n.name RETURN count(n) AS mismatched")
      echo "integrity: blank File rows=${f:-?} Function rows=${g:-?}; Function ids without their name=${m:-?}"
      [ "${f:-0}" != 0 ] || [ "${g:-0}" != 0 ] || [ "${m:-0}" != 0 ]
    }
    gitnexus analyze --index-only
    if damaged; then
      echo "integrity: damaged rows after the incremental refresh (GitNexus#3818); rebuilding with --force"
      gitnexus analyze --index-only --force
      if damaged; then echo "integrity: still damaged after a full rebuild; do not trust impact or context"; fi
    fi
  ' > "$ROOT/.gitnexus/refresh.log" 2>&1 &
) > /dev/null 2>&1 < /dev/null
exit 0
