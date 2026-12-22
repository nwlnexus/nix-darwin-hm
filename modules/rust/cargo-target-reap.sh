# Remove idle cargo target dirs that no project resolves to (#217).
# Service script for modules/rust/rust.nix (wrapped by writeShellApplication: bash, set -euo pipefail). Linux only.
#
#   cargo-target-reap [root...]        default roots: ~/.cache ~/projects/.cache
#   CARGO_TARGET_REAP_DAYS=<n>         idle threshold in days (default 14)
#
# Agent sessions build into ad-hoc target dirs outside any project (CARGO_TARGET_DIR=~/.cache/<name>). cargo-sweep
# walks projects and asks `cargo metadata` for each one's target dir, so it never visits those, and nothing else
# removed them. This pass deletes each cargo target dir under the roots in which no file changed for the threshold.
# The whole dir goes, not single artifacts: an idle ad-hoc dir has no project left to rebuild into it.
#
# A dir is a cargo target dir only when it holds both
#   - CACHEDIR.TAG with cargo's own tag line, and
#   - .rustc_info.json, or a .cargo-lock in a profile dir (debug/, release/, or <triple>/debug/ and the like).
# The tag alone is not enough: cargo writes the same tag into a CARGO_HOME registry and git cache, which must stay.
# The search stops four levels below a root and never crosses a filesystem; a root itself is never removed, and
# neither is anything mounted inside a target dir. Idle is by modification time only: a dir that is only read
# (binaries run, nothing rebuilt) counts as idle and costs one rebuild.
days="${CARGO_TARGET_REAP_DAYS:-14}"
case "$days" in
'' | *[!0-9]*)
  echo "cargo-target-reap: CARGO_TARGET_REAP_DAYS must be a whole number of days, got '$days'" >&2
  exit 2
  ;;
esac

if [ "$#" -gt 0 ]; then
  roots=("$@")
else
  roots=("$HOME/.cache" "$HOME/projects/.cache")
fi

is_target_dir() {
  [ -e "$1/.rustc_info.json" ] && return 0
  [ -n "$(find "$1" -mindepth 2 -maxdepth 3 -type f -name .cargo-lock -print -quit)" ]
}

for root in "${roots[@]}"; do
  [ -d "$root" ] || continue
  # Collect first, delete after: never remove under a running find.
  mapfile -d "" tags < <(find "$root" -xdev -maxdepth 4 -type f -name CACHEDIR.TAG -print0)
  for tag in "${tags[@]}"; do
    grep -q 'cache directory tag created by cargo' "$tag" 2>/dev/null || continue
    dir="$(dirname "$tag")"
    [ -d "$dir" ] || continue
    # Never a root itself: a root also holds things that are not build output.
    [ "$dir" -ef "$root" ] && continue
    is_target_dir "$dir" || continue
    if [ -n "$(find "$dir" -xdev -type f -mtime "-$days" -print -quit)" ]; then
      echo "keeping $dir (changed within $days days)"
      continue
    fi
    echo "removing idle cargo target dir $dir ($(du -sh "$dir" | cut -f1), no change for $days days)"
    rm -rf --one-file-system -- "$dir"
  done
done
