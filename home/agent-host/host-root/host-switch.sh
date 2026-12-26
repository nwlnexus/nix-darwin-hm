# host-switch: apply the merged main of this repository to this host, first the system (a root job, olympus-sdk#1736),
# then this user's home at the same commit. Safe for agents to start: neither half takes anything but merged main.
#
# The home half stops when it would restart the session service (Remote Control): that is the owner's to do.
#
# Set by ../host-root.nix: REPO, HOST, REV_FILE.
set -euo pipefail

[ "$#" -eq 0 ] || {
  echo "host-switch takes no arguments: it applies merged main" >&2
  exit 2
}
export NIX_CONFIG="extra-experimental-features = nix-command flakes"

echo "==> system: olympus-switch.service"
if ! sudo -n /usr/bin/systemctl start olympus-switch.service; then
  echo "the system half failed; its log: journalctl -u olympus-switch.service -n 50" >&2
  exit 1
fi
rev="$(cat "$REV_FILE")"
[[ "$rev" =~ ^[0-9a-f]{40}$ ]] || {
  echo "the system half named no commit" >&2
  exit 1
}

echo "==> home: $USER@$HOST at $rev"
new="$(nix build --no-link --print-out-paths "github:$REPO/$rev#homeConfigurations.\"$USER@$HOST\".activationPackage")"
units="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
for tool in claude codex; do
  for u in "$units/$tool"-rc-*.service "$new/home-files/.config/systemd/user/$tool"-rc-*.service; do
    [ -e "$u" ] || continue
    name="$(basename "$u")"
    if ! cmp -s "$units/$name" "$new/home-files/.config/systemd/user/$name"; then
      echo "the system half is done, but the home half changes the session service ($name) and would restart it." >&2
      echo "nothing in the home was changed. The owner runs, from a terminal outside a session: scripts/linux-switch.sh" >&2
      exit 3
    fi
  done
done
HOME_MANAGER_BACKUP_EXT=backup "$new/activate"
echo "==> done: $rev"
