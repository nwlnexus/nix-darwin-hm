# root-run COMMAND [ARG...]: run a command as root while the owner has root unlocked (root-unlock), else say it is locked.
# root-run --status and root-run --lock need no unlock.
set -euo pipefail

case "${1:-}" in
  --status) exec sudo -n /etc/olympus/root-gate status ;;
  --lock) exec sudo -n /etc/olympus/root-gate lock ;;
  "" | -*)
    echo "usage: root-run COMMAND [ARG...] | root-run --status | root-run --lock" >&2
    exit 2
    ;;
  *) exec sudo -n /etc/olympus/root-gate run "$@" ;;
esac
