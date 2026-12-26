# /etc/olympus/root-gate (root, through sudo without a password): run a command as root while the owner has root
# unlocked, and refuse otherwise.
#
# The unlock is a file in /run holding a time since boot, written by ./unlock.sh. It needs nothing to close it: the
# time passes, and a reboot empties /run. Commands run in a systemd scope that ends with the unlock, so none, nor
# anything it left in the background, stays root after it. A command that asks systemd for a unit of its own
# (systemd-run, systemctl) is outside that.
#
# Set by ./default.nix: STATE_DIR, UPTIME_FILE and PATH.
set -euo pipefail

say() { echo "root-gate: $*" >&2; }

usage() {
  say "usage: root-gate run COMMAND [ARG...] | status | lock"
  exit 2
}

# Seconds of the unlock that are left; 0 when locked. Anything unexpected counts as locked.
left() {
  local f="$STATE_DIR/until" until now
  if [ -L "$f" ] || [ ! -f "$f" ] || [ "$(stat -c %u "$f")" != "$(id -u)" ]; then
    echo 0
    return
  fi
  until="$(head -c 20 "$f")"
  now="$(cut -d. -f1 "$UPTIME_FILE")"
  if [[ "$until" =~ ^[0-9]{1,12}$ ]] && [[ "$now" =~ ^[0-9]{1,12}$ ]] && ((until > now && until - now <= 1800)); then
    echo $((until - now))
  else
    echo 0
  fi
}

[ "$(id -u)" = 0 ] || {
  say "must run as root"
  exit 1
}

case "${1:-}" in
  run)
    shift
    [ "$#" -gt 0 ] || usage
    secs="$(left)"
    if [ "$secs" -eq 0 ]; then
      logger --size 64KiB -t olympus-root -- "refused, locked: user=${SUDO_USER:-?} command=$(printf '%q ' "$@")"
      say "root is locked. The owner can unlock it for 30 minutes with: root-unlock \"reason\""
      exit 77
    fi
    # The log must hold the whole command, so one that would be cut is refused.
    entry="run: user=${SUDO_USER:-?} seconds_left=$secs directory=$PWD command=$(printf '%q ' "$@")"
    if [ "$(printf %s "$entry" | wc -c)" -gt 60000 ]; then
      say "the command is too long to log; put it in a script"
      exit 2
    fi
    logger --size 64KiB -t olympus-root -- "$entry"
    # Without this, su and sudo -i open a login session, which moves them out of the scope and past its end.
    export XDG_SESSION_CLASS=none
    # The scope's name tells ./unlock.sh that it is called from here. --expand-environment=no: the command must run as
    # given; systemd-run would replace ${X} in its arguments.
    exec systemd-run --quiet --scope --collect --unit="olympus-root-$$-$(cut -d' ' -f1 "$UPTIME_FILE" | tr -d .)" \
      --expand-environment=no -p "RuntimeMaxSec=${secs}s" -p TimeoutStopSec=5s -- "$@"
    ;;
  status)
    [ "$#" -eq 1 ] || usage
    secs="$(left)"
    if [ "$secs" -eq 0 ]; then echo "locked"; else echo "unlocked for $((secs / 60)) min $((secs % 60)) s"; fi
    ;;
  lock)
    [ "$#" -eq 1 ] || usage
    rm -f "$STATE_DIR/until"
    logger -t olympus-root -- "locked: user=${SUDO_USER:-?}"
    echo "locked; commands already running end when their time is up"
    ;;
  *) usage ;;
esac
