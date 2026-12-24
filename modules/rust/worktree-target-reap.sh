# Remove the cargo target dirs of git worktrees that are finished and not in use.
# Service script for modules/rust/rust.nix (wrapped by writeShellApplication: bash, set -euo pipefail). Linux only.
#
#   worktree-target-reap [--dry-run] [root...]   default root: ~/projects
#   WORKTREE_TARGET_REAP_IDLE_HOURS=<n>          keep a target dir changed within n hours (default 6)
#   WORKTREE_TARGET_REAP_REMOTE_TIMEOUT=<n>      seconds to wait for a remote's branch list (default 30)
#
# Every worktree builds its own target/, and the weekly sweep only drops artifacts unused for 30 days, so worktrees
# of merged pull requests pile up. This pass deletes ONLY cargo target dirs (is_target_dir in cargo-target-lib.sh,
# which rust.nix puts in front of this file) of LINKED worktrees. The worktree, its files and its branch stay, and a
# repository's main checkout is never looked at. Every doubt keeps the dir.
#
# Finished means one of
#   - the branch was pushed under its own name, the remote no longer has it (our repositories delete the head branch
#     on merge), and HEAD is exactly the last pushed commit (the remote-tracking ref; pruned = cannot tell = keep);
#   - HEAD is detached, no rebase, merge, cherry-pick, revert or bisect is under way, and the commit is in origin's
#     default branch.
# The remote is only asked for its branch list (git ls-remote): no fetch, no prune, no ref changes.
#
# Not in use means: no process of this user has its cwd, executable, an open or a mapped file below the worktree,
# and nothing in the target dir changed for the idle time. Both are read right before each delete. A locked
# worktree counts as in use.
dry_run=0
roots=()
for arg in "$@"; do
  case "$arg" in
  --dry-run) dry_run=1 ;;
  -*)
    echo "usage: worktree-target-reap [--dry-run] [root...]" >&2
    exit 2
    ;;
  *) roots+=("$arg") ;;
  esac
done
[ "${#roots[@]}" -gt 0 ] || roots=("$HOME/projects")

idle_hours="${WORKTREE_TARGET_REAP_IDLE_HOURS:-6}"
remote_timeout="${WORKTREE_TARGET_REAP_REMOTE_TIMEOUT:-30}"
for n in "$idle_hours" "$remote_timeout"; do
  case "$n" in
  '' | *[!0-9]* | 0*)
    echo "worktree-target-reap: the idle hours and the remote timeout must be whole numbers above 0, got '$n'" >&2
    exit 2
    ;;
  esac
done

# Never act on a repository named by the caller's environment, never write an index, never ask for a password.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
export GIT_OPTIONAL_LOCKS=0 GIT_TERMINAL_PROMPT=0
export GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh -o BatchMode=yes -o ConnectTimeout=15}"

# remote_refs REPO REMOTE: sets $refs to the remote's HEAD and branches; fails when the remote gives no usable
# answer. One question per repository and remote, a failure included.
declare -A refs_cache=()
remote_refs() {
  local key="$1|$2"
  if [ -z "${refs_cache[$key]+set}" ]; then
    refs_cache[$key]="$(timeout -k 5 "$remote_timeout" \
      git -C "$1" ls-remote --symref -- "$2" HEAD 'refs/heads/*' </dev/null 2>/dev/null)" || refs_cache[$key]=""
  fi
  refs="${refs_cache[$key]}"
  # An answer without a single branch says nothing about the one we look for.
  grep -q $'\trefs/heads/' <<<"$refs"
}

# finished REPO WORKTREE: sets $why either way.
finished() {
  local repo="$1" wt="$2" head branch remote merge pushed gitdir default state
  why="cannot read its git state"
  head="$(git -C "$wt" rev-parse --verify --quiet 'HEAD^{commit}')" || return 1
  gitdir="$(git -C "$wt" rev-parse --absolute-git-dir)" || return 1

  if branch="$(git -C "$wt" symbolic-ref --quiet HEAD)"; then
    branch="${branch#refs/heads/}"
    remote="$(git -C "$wt" config --get "branch.$branch.remote")" || remote=""
    merge="$(git -C "$wt" config --get "branch.$branch.merge")" || merge=""
    # A new branch can track the branch it was cut from (main, or a parent feature branch): that is not a push.
    if [ -z "$remote" ] || [ "$remote" = . ] || [ "$merge" != "refs/heads/$branch" ]; then
      why="branch $branch was never pushed under its own name"
      return 1
    fi
    pushed="$(git -C "$wt" rev-parse --verify --quiet "refs/remotes/$remote/$branch^{commit}")" || {
      why="branch $branch has no remote-tracking ref, cannot tell what was pushed"
      return 1
    }
    if [ "$head" != "$pushed" ]; then
      why="branch $branch is not at its last pushed commit"
      return 1
    fi
    if ! remote_refs "$repo" "$remote"; then
      why="no branch list from remote $remote"
      return 1
    fi
    if cut -f2 <<<"$refs" | grep -Fxq -- "refs/heads/$branch"; then
      why="branch $branch is still on $remote"
      return 1
    fi
    why="branch $branch is gone from $remote"
    return 0
  fi

  for state in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG; do
    if [ -e "$gitdir/$state" ]; then
      why="detached HEAD with $state present"
      return 1
    fi
  done
  if ! remote_refs "$repo" origin; then
    why="no branch list from remote origin"
    return 1
  fi
  default="$(sed -n 's|^ref: refs/heads/\(.*\)\tHEAD$|\1|p' <<<"$refs")"
  if [ -z "$default" ] || ! git -C "$wt" merge-base --is-ancestor "$head" "refs/remotes/origin/$default" 2>/dev/null; then
    why="detached HEAD is not known to be in origin's default branch"
    return 1
  fi
  why="detached HEAD is in origin/$default"
}

# process_inside DIR: a process of this user has its cwd, executable, an open or a mapped file at or below DIR.
# Other users' processes cannot be read and are not seen. No reading at all counts as "inside".
process_inside() {
  local paths
  paths="$(
    find /proc/[0-9]*/cwd /proc/[0-9]*/exe /proc/[0-9]*/fd -maxdepth 1 -type l -printf '%l\n' 2>/dev/null || true
    cat /proc/[0-9]*/maps 2>/dev/null | sed -n 's|^[^/]*\(/.*\)$|\1|p' | sort -u || true
  )"
  [ -n "$paths" ] || return 0
  DIR="$1" awk 'BEGIN { d = ENVIRON["DIR"] } $0 == d || index($0, d "/") == 1 { hit = 1 } END { exit !hit }' <<<"$paths"
}

# changed_recently DIR: something in it changed within the idle time, or it cannot be read completely.
changed_recently() {
  local hit
  hit="$(find "$1" -xdev -mmin "-$((idle_hours * 60))" -print -quit 2>/dev/null)" || return 0
  [ -n "$hit" ]
}

# in_use WORKTREE DIR: sets $why when it is.
in_use() {
  if process_inside "$1"; then
    why="in use by a process"
  elif changed_recently "$2"; then
    why="changed within $idle_hours hours"
  else
    return 1
  fi
}

# own_target WORKTREE DIR: DIR is build output of this very worktree and of nothing else.
own_target() {
  [ ! -L "$2" ] && [ "$(realpath -e -- "$2")" = "$2" ] || return 1
  # A clone, submodule or other worktree nested in this one owns its own target dir.
  [ "$(git -C "$(dirname "$2")" rev-parse --show-toplevel 2>/dev/null)" = "$1" ] || return 1
  # Tracked files are the worktree's files, and a repository inside the dir is not build output.
  [ -z "$(git -C "$1" ls-files -- "$2" | head -c 1)" ] || return 1
  [ -z "$(find "$2" -xdev -name .git -print -quit)" ]
}

human() { numfmt --to=iec --from-unit=1024 "$1"; }

removed=0
removed_kib=0
kept=0
kept_kib=0
failed=0

# visit REPO WORKTREE LOCKED
visit() {
  local repo="$1" wt="$2" locked="$3" tag dir seen done_wt finish_why reason note="" dirty kib
  local tags=() dirs=()
  # A linked worktree has a .git file and its own dir under the repository's worktrees/.
  [ -f "$wt/.git" ] || return 0
  wt="$(realpath -e -- "$wt")" || return 0
  case "$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null)" in
  */worktrees/*) ;;
  *) return 0 ;;
  esac

  mapfile -d "" tags < <(
    find "$wt" -xdev -maxdepth 7 \( -name node_modules -o -name .git \) -prune \
      -o -type f -name CACHEDIR.TAG -printf '%h\0' 2>/dev/null | sort -z
  )
  for tag in "${tags[@]}"; do
    [ "$tag" != "$wt" ] || continue
    # Only the outermost dir: one inside another target dir goes, or stays, with it.
    for seen in "${dirs[@]}"; do
      [[ "$tag" != "$seen"/* ]] || continue 2
    done
    is_target_dir "$tag" || continue
    if own_target "$wt" "$tag"; then
      dirs+=("$tag")
    else
      echo "ignoring $tag (not only build output of this worktree)"
    fi
  done
  if [ "${#dirs[@]}" -eq 0 ]; then
    echo "skipping $wt (no cargo target dir)"
    return 0
  fi

  done_wt=1
  if [ "$locked" -eq 1 ]; then
    why="worktree is locked"
    done_wt=0
  elif ! finished "$repo" "$wt"; then
    done_wt=0
  fi
  finish_why="$why"
  dirty="$(git -C "$wt" status --porcelain 2>/dev/null | wc -l)" || dirty=0
  [ "$dirty" -eq 0 ] || note="; $dirty uncommitted files, not touched"

  for dir in "${dirs[@]}"; do
    kib="$(du -skx -- "$dir" 2>/dev/null | cut -f1)" || true
    kib="${kib:-0}"
    # The in-use check comes after the slow du, so nothing stands between it and the delete.
    reason="$finish_why"
    if [ "$done_wt" -eq 0 ] || in_use "$wt" "$dir"; then
      [ "$done_wt" -eq 0 ] || reason="$why"
      echo "keeping $dir ($(human "$kib"); $reason$note)"
      kept=$((kept + 1))
      kept_kib=$((kept_kib + kib))
      continue
    fi
    if [ "$dry_run" -eq 1 ]; then
      echo "would remove $dir ($(human "$kib"); $reason$note)"
    else
      echo "removing $dir ($(human "$kib"); $reason$note)"
      if ! rm -rf --one-file-system -- "$dir"; then
        echo "worktree-target-reap: could not remove all of $dir" >&2
        failed=1
        continue
      fi
    fi
    removed=$((removed + 1))
    removed_kib=$((removed_kib + kib))
  done
}

for root in "${roots[@]}"; do
  root="$(realpath -e -- "$root" 2>/dev/null)" || continue
  mapfile -d "" gitdirs < <(
    find "$root" -xdev -maxdepth 5 \( -name node_modules -o -name target -o -name .worktrees \) -prune \
      -o -type d -name .git -print0 -prune 2>/dev/null | sort -z
  )
  for gitdir in "${gitdirs[@]}"; do
    repo="$(dirname "$gitdir")"
    mapfile -d "" fields < <(git -C "$repo" worktree list --porcelain -z 2>/dev/null)
    # The first record is the main checkout: skipped. An empty field ends a record.
    index=0
    wt=""
    locked=0
    for field in "${fields[@]}"; do
      case "$field" in
      "worktree "*) wt="${field#worktree }" ;;
      locked | "locked "*) locked=1 ;;
      "")
        if [ "$index" -gt 0 ] && [ -n "$wt" ]; then visit "$repo" "$wt" "$locked"; fi
        index=$((index + 1))
        wt=""
        locked=0
        ;;
      esac
    done
  done
done

verb="removed"
[ "$dry_run" -eq 0 ] || verb="would remove"
echo "total: $verb $removed target dirs ($(human "$removed_kib")), kept $kept ($(human "$kept_kib"))"
exit "$failed"
