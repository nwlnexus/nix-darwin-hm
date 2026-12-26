# /etc/olympus/root-unlock (root, through sudo WITH the owner's password): unlock ./gate.sh for 30 minutes.
# Needs neither the network nor Hermes. Calling it again starts a new 30 minutes.
#
# Set by ./default.nix: STATE_DIR, UPTIME_FILE and PATH.
set -euo pipefail

reason="${*:-}"
if [ -z "${reason// /}" ]; then
  echo "root-unlock: say why, for the log: root-unlock \"reason\"" >&2
  exit 2
fi
[ "$(id -u)" = 0 ] || {
  echo "root-unlock: must run as root" >&2
  exit 1
}

now="$(cut -d. -f1 "$UPTIME_FILE")"
[[ "$now" =~ ^[0-9]{1,12}$ ]] || {
  echo "root-unlock: cannot read the time since boot; nothing unlocked" >&2
  exit 1
}
logger -t olympus-root -- "unlocked for 30 minutes: user=${SUDO_USER:-?} reason=$(printf '%q' "$reason")"
umask 022
mkdir -p "$STATE_DIR"
rm -f "$STATE_DIR/until"
echo $((now + 1800)) >"$STATE_DIR/until"
echo "root is unlocked for 30 minutes. Agents and you can use: root-run COMMAND. Close it early with: root-run --lock"
