#!/usr/bin/env bash
# Behaviour tests for modules/rust/worktree-target-reap.sh (the daily Linux pass that removes the cargo target dirs of
# finished git worktrees): only the target dir of a merged, idle, linked worktree goes; every doubt keeps it. Runs on
# temp git repositories with local bare remotes.
#   bash tests/worktree-target-reap.sh        (Linux; needs bash, git, find, awk; `just test-worktree-target-reap`)
# shellcheck disable=SC2016  # the grep pattern at the end is quoted on purpose
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(realpath "$(mktemp -d)")"
holders=()
cleanup() {
  [ "${#holders[@]}" -eq 0 ] || kill "${holders[@]}" 2>/dev/null
  rm -rf "$tmp"
}
trap cleanup EXIT
# The service script is the shared library plus the script, joined as modules/rust/rust.nix joins them.
script="$tmp/worktree-target-reap"
cat "$here/../modules/rust/cargo-target-lib.sh" "$here/../modules/rust/worktree-target-reap.sh" >"$script"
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
logged() { grep -Fq -- "$1" <<<"$out"; }
# keeps WORKTREE REASON: its target dir is still there and the log gives that reason.
keeps() { [ -e "$1/target/debug/deps/liba.rlib" ] && grep -F -- "keeping $1/target (" <<<"$out" | grep -Fq -- "; $2"; }

export HOME="$tmp/home" GIT_CONFIG_GLOBAL="$tmp/gitconfig" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
git config --global user.name test
git config --global user.email test@example.invalid
git config --global init.defaultBranch main
git config --global advice.detachedHead false

# target DIR: a cargo target dir as cargo lays it out, last changed 20 hours ago.
target() {
  mkdir -p "$1/debug/deps"
  printf 'Signature: 8a477f597d28d172789f06886806bc55\n# This file is a cache directory tag created by cargo.\n' >"$1/CACHEDIR.TAG"
  echo '{}' >"$1/.rustc_info.json"
  : >"$1/debug/.cargo-lock"
  echo x >"$1/debug/deps/liba.rlib"
  age "$1"
}
age() { find "$1" -exec touch -d '20 hours ago' {} +; }
# repo NAME: a clone with one commit on main at $projects/NAME, remote at $tmp/remotes/NAME.git.
projects="$tmp/projects"
repo() {
  git init -q --bare "$tmp/remotes/$1.git"
  git clone -q "$tmp/remotes/$1.git" "$projects/$1" 2>/dev/null
  echo target >"$projects/$1/.gitignore"
  git -C "$projects/$1" add .gitignore
  git -C "$projects/$1" commit -qm init
  git -C "$projects/$1" push -qu origin main
}
commit() { git -C "$1" commit -q --allow-empty -m "${2:-work}"; }
# worktree REPO NAME: a linked worktree on a pushed branch NAME with one commit and an idle target dir.
worktree() {
  local wt="$projects/$1/.worktrees/$2"
  git -C "$projects/$1" worktree add -q --no-track -b "$2" "$wt" origin/main
  commit "$wt"
  git -C "$wt" push -qu origin "$2"
  target "$wt/target"
}
# merged REPO NAME: the remote deletes the branch, as it does on merge; the clone's own refs stay.
merged() { git -C "$tmp/remotes/$1.git" update-ref -d "refs/heads/$2"; }

repo app
app="$projects/app"
w="$app/.worktrees"
target "$app/target"

for b in idle dirty parent-target recent cwd openfile symlink nottarget tracked nested locked ahead pruned renamed rebasing; do
  worktree app "$b"
  merged app "$b"
done
worktree app open

echo keep >"$w/dirty/notes.txt"
mkdir -p "$w/parent-target/crates"
mv "$w/parent-target/target" "$w/parent-target/crates/target"
target "$w/parent-target/crates/target/llvm-cov-target"
age "$w/parent-target/crates/target"
touch "$w/recent/target/debug/deps/liba.rlib"
mv "$w/symlink/target" "$tmp/elsewhere"
ln -s "$tmp/elsewhere" "$w/symlink/target"
rm "$w/nottarget/target/CACHEDIR.TAG"
git -C "$w/tracked" add -f target/debug/deps/liba.rlib
# A clone inside the worktree: another repository's main checkout.
rm -rf "$w/nested/target"
git clone -q "$tmp/remotes/app.git" "$w/nested/vendor/clone"
target "$w/nested/vendor/clone/target"
git -C "$app" worktree lock "$w/locked"
commit "$w/ahead" "not pushed"
git -C "$app" update-ref -d refs/remotes/origin/pruned
git -C "$w/renamed" branch -q -m renamed local-name

# Never pushed: no upstream; and one that only tracks the branch it was cut from, which is gone.
git -C "$app" worktree add -q --no-track -b unpushed "$w/unpushed" origin/main
target "$w/unpushed/target"
git -C "$app" worktree add -q --track -b child "$w/child" origin/idle
target "$w/child/target"

# Detached: at main, at an unmerged commit, and at main in the middle of a rebase.
git -C "$app" worktree add -q --detach "$w/detached" origin/main
target "$w/detached/target"
git -C "$app" worktree add -q --detach "$w/detached-work" origin/main
commit "$w/detached-work"
target "$w/detached-work/target"
git -C "$w/rebasing" checkout -q --detach origin/main
mkdir "$(git -C "$w/rebasing" rev-parse --absolute-git-dir)/rebase-merge"

# A remote that cannot be reached, and one that answers with no branches.
repo offline
worktree offline feature
git -C "$projects/offline" worktree add -q --detach "$projects/offline/.worktrees/detached" origin/main
target "$projects/offline/.worktrees/detached/target"
mv "$tmp/remotes/offline.git" "$tmp/remotes/offline.away"
repo empty
worktree empty feature
rm -rf "$tmp/remotes/empty.git"
git init -q --bare "$tmp/remotes/empty.git"

# A path with spaces, one level further down.
mkdir -p "$projects/group"
repo "group/my app"
worktree "group/my app" spaced
merged "group/my app" spaced

(cd "$w/cwd" && exec sleep 300) &
holders+=("$!")
sleep 300 9<"$w/openfile/.gitignore" &
holders+=("$!")
for _ in $(seq 50); do
  [ "$(readlink "/proc/${holders[0]}/cwd")" = "$w/cwd" ] && [ -e "/proc/${holders[1]}/fd/9" ] && break
  sleep 0.1
done

refs_before="$(git -C "$app" for-each-ref; git -C "$app" worktree list)"
out="$(reap --dry-run "$projects")"
check "dry run exits 0" [ "$?" -eq 0 ]
check "dry run names what it would remove" logged "would remove $w/idle/target ("
check "dry run removes nothing" kept "$w/idle/target/debug/deps/liba.rlib"

out="$(reap "$projects" 2>&1)"
check "exits 0" [ "$?" -eq 0 ]
check "merged and idle: target dir removed" gone "$w/idle/target"
check "merged and idle: worktree kept" kept "$w/idle/.gitignore"
check "merged and idle: branch kept" git -C "$app" show-ref -q --verify refs/heads/idle
check "no ref or worktree changed" [ "$refs_before" = "$(git -C "$app" for-each-ref; git -C "$app" worktree list)" ]
check "uncommitted files: target dir removed" gone "$w/dirty/target"
check "uncommitted files: kept" kept "$w/dirty/notes.txt"
check "uncommitted files: logged" logged "branch dirty is gone from origin; 1 uncommitted files, not touched)"
check "target dir of a crate below the top removed" gone "$w/parent-target/crates/target"
check "a target dir inside a target dir is not counted twice" [ "$(grep -c "$w/parent-target/" <<<"$out")" -eq 1 ]
check "detached at a merged commit: removed" gone "$w/detached/target"
check "path with spaces: removed" gone "$projects/group/my app/.worktrees/spaced/target"
check "main checkout kept" kept "$app/target/debug/deps/liba.rlib"
check "open branch kept" keeps "$w/open" "branch open is still on origin"
check "unpushed commits kept" keeps "$w/ahead" "branch ahead is not at its last pushed commit"
check "pruned remote-tracking ref kept" keeps "$w/pruned" "branch pruned has no remote-tracking ref"
check "renamed branch kept" keeps "$w/renamed" "branch local-name was never pushed"
check "never pushed kept" keeps "$w/unpushed" "branch unpushed was never pushed"
check "never pushed, tracks a gone parent branch: kept" keeps "$w/child" "branch child was never pushed"
check "detached at an unmerged commit kept" keeps "$w/detached-work" "detached HEAD is not known to be in"
check "detached in a rebase kept" keeps "$w/rebasing" "detached HEAD with rebase-merge present"
check "remote unreachable kept" keeps "$projects/offline/.worktrees/feature" "no branch list from remote origin"
check "remote unreachable, detached at main: kept" keeps "$projects/offline/.worktrees/detached" "no branch list from remote origin"
check "remote without branches kept" keeps "$projects/empty/.worktrees/feature" "no branch list from remote origin"
check "process with its cwd inside kept" keeps "$w/cwd" "in use by a process"
check "process with an open file inside kept" keeps "$w/openfile" "in use by a process"
check "recently built kept" keeps "$w/recent" "changed within 6 hours"
check "locked worktree kept" keeps "$w/locked" "worktree is locked"
check "symlinked target kept" kept "$w/symlink/target/CACHEDIR.TAG"
check "a dir named target that is not cargo's kept" kept "$w/nottarget/target/debug/deps/liba.rlib"
check "target dir with a tracked file kept" kept "$w/tracked/target/debug/deps/liba.rlib"
check "main checkout of a clone inside a worktree kept" kept "$w/nested/vendor/clone/target/CACHEDIR.TAG"
check "total logged" logged "total: removed 5 target dirs ("

# The idle time comes from the environment; the default root is ~/projects.
age "$w/recent/target"
WORKTREE_TARGET_REAP_IDLE_HOURS=48 reap "$projects" >/dev/null
check "WORKTREE_TARGET_REAP_IDLE_HOURS=48 keeps a 20-hour-old dir" kept "$w/recent/target"
WORKTREE_TARGET_REAP_IDLE_HOURS=x reap "$projects" >/dev/null 2>&1
check "bad idle time exits 2" [ "$?" -eq 2 ]
reap --force "$projects" >/dev/null 2>&1
check "unknown option exits 2" [ "$?" -eq 2 ]
check "neither removes anything" kept "$w/recent/target"
ln -s "$projects" "$HOME/projects"
reap >/dev/null
check "default root ~/projects swept, through a symlink" gone "$w/recent/target"
check "missing root: exit 0" reap "$tmp/does-not-exist"
check "removal stays on one filesystem" grep -Fq 'rm -rf --one-file-system -- "$dir"' "$script"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
