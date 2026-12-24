# Shared by cargo-target-reap.sh and worktree-target-reap.sh: modules/rust/rust.nix puts this file in front of each
# (and so do their tests), so both delete by the same definition of "a cargo target dir".
#
# A dir is a cargo target dir only when it holds both
#   - CACHEDIR.TAG with cargo's own tag line, and
#   - .rustc_info.json, or a .cargo-lock in a profile dir (debug/, release/, or <triple>/debug/ and the like).
# The tag alone is not enough: cargo writes the same tag into a CARGO_HOME registry and git cache, which must stay.
is_target_dir() {
  grep -q 'cache directory tag created by cargo' "$1/CACHEDIR.TAG" 2>/dev/null || return 1
  [ -e "$1/.rustc_info.json" ] && return 0
  [ -n "$(find "$1" -mindepth 2 -maxdepth 3 -type f -name .cargo-lock -print -quit)" ]
}

