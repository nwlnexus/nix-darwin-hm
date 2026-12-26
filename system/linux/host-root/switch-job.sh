# olympus-switch.service (root): apply this host's system-manager config from the merged main branch on GitHub.
#
# It takes no arguments and reads nothing a user can write: the branch's commit comes from GitHub, and the switch uses
# exactly that commit. So whoever may start the job can only ever apply what was merged.
#
# Set by ./default.nix: REPO (owner/name), HOST, and PATH.
set -euo pipefail

if [ "$#" -ne 0 ]; then
  echo "olympus-switch takes no arguments" >&2
  exit 2
fi

# The full ref name, so a tag called "main" cannot stand in for the branch.
rev="$(git ls-remote "https://github.com/$REPO" refs/heads/main | cut -f1)"
if ! [[ "$rev" =~ ^[0-9a-f]{40}$ ]]; then
  echo "could not read the commit of main in $REPO; nothing changed" >&2
  exit 1
fi
flake="github:$REPO/$rev"

echo "applying $REPO main at $rev on $HOST"
rm -f "$RUNTIME_DIRECTORY/rev"
nix run "$flake#system-manager" -- switch --flake "$flake#$HOST"

# As scripts/linux-switch.sh: never reload sshd with a config it refuses. /run/sshd may not exist (socket activation).
install -d -m 0755 /run/sshd
if ! sshd -t; then
  echo "sshd refuses its config; not reloaded, the running one keeps its old config" >&2
  exit 1
fi
systemctl try-reload-or-restart ssh

echo "$rev" >"$RUNTIME_DIRECTORY/rev"
echo "done: $rev"
