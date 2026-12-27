#!/usr/bin/env bash
# Behaviour of the switch job, the root unlock and their commands (system/linux/host-root, home/agent-host/host-root;
# olympus-sdk#1736), with every program that would touch the system stubbed. Needs no root.
#   bash tests/host-root.sh      (`just test-host-root`)
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else fail=1; printf 'FAIL %s\n  got  %s\n  want %s\n' "$1" "$2" "$3"; fi; }
has() { if [[ "$2" == *"$3"* ]]; then echo "ok   $1"; else fail=1; printf 'FAIL %s\n  got  %s\n  want it to contain %s\n' "$1" "$2" "$3"; fi; }

bin="$tmp/bin"
log="$tmp/log"
mkdir -p "$bin" "$tmp/state" "$tmp/rt"
stub() { printf '#!%s\n%s\n' "$(command -v bash)" "$2" >"$bin/$1" && chmod +x "$bin/$1"; }
stub logger 'echo "logger $*" >>"$LOG"'
stub id 'echo "${FAKE_UID:-0}"'
stub stat 'echo "${FAKE_OWNER:-0}"'
stub systemd-run 'echo "systemd-run $* class=${XDG_SESSION_CLASS:-}" >>"$LOG"'
stub git 'echo "git $*" >>"$LOG"; printf "%s" "${LS_REMOTE:-}"'
stub nix 'echo "nix $*" >>"$LOG"; [ "$1" != build ] || echo "$NEW"'
stub sshd 'exit "${SSHD_RC:-0}"'
stub systemctl 'echo "systemctl $*" >>"$LOG"'
stub install 'true'
stub sudo 'echo "sudo $*" >>"$LOG"; exit "${SUDO_RC:-0}"'

# run FILE [ARG...]: the script with the variables its Nix wrapper sets; output in $out, exit code in $rc.
run() {
  local f="$1"
  shift
  : >"$log"
  rc=0
  # shellcheck disable=SC2016 # expanded by the inner bash
  out="$(LOG="$log" STATE_DIR="$tmp/state" UPTIME_FILE="$tmp/uptime" RUNTIME_DIRECTORY="$tmp/rt" REV_FILE="$tmp/rt/rev" CGROUP_FILE="$tmp/cgroup" \
    REPO=o/r HOST=h USER=u HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/home/.config" PATH="$bin:$PATH" \
    bash -c 'f="$1"; shift; . "$f"' x "$here/$f" "$@" 2>&1)" || rc=$?
}
gate=system/linux/host-root/gate.sh
unlock=system/linux/host-root/unlock.sh
job=system/linux/host-root/switch-job.sh
switch=home/agent-host/host-root/host-switch.sh
rootrun=home/agent-host/host-root/root-run.sh

echo "0::/user.slice/user-1000.slice/session-1.scope" >"$tmp/cgroup"
echo "1000.50 1.0" >"$tmp/uptime"
run $gate run id
check "locked: refused" "$rc" 77
has "locked: logged" "$(cat "$log")" "refused, locked"
run $unlock
check "unlock without a reason" "$rc" 2
run $unlock "  "
check "unlock with a blank reason" "$rc" 2
FAKE_UID=1000 run $unlock why
check "unlock without root" "$rc" 1
[ ! -e "$tmp/state/until" ] || check "nothing unlocked so far" unlocked locked
run $unlock "atlas is down"
check "unlock" "$rc $(cat "$tmp/state/until")" "0 2800"
has "unlock: logged with the reason" "$(cat "$log")" 'reason=atlas\ is\ down'
run $gate run apt-get install -y "a b"
check "unlocked: runs" "$rc" 0
has "unlocked: limited to what is left" "$(cat "$log")" "RuntimeMaxSec=1800s"
has "unlocked: arguments pass whole" "$(cat "$log")" "-- apt-get install -y a b"
has "unlocked: arguments are not expanded" "$(cat "$log")" "--expand-environment=no"
has "unlocked: su opens no session of its own" "$(cat "$log")" "class=none"
has "unlocked: logged" "$(cat "$log")" 'command=apt-get install -y a\ b'
run $gate run echo "$(printf '%070000d' 0)"
check "unlocked: a command too long to log is refused" "$rc $(grep -c '^systemd-run' "$log" || true)" "2 0"
echo "0::/system.slice/olympus-root-12-100050.scope" >"$tmp/cgroup"
echo "2000.00 1.0" >"$tmp/uptime"
run $unlock more
check "no longer unlock from inside root-run" "$rc $(cat "$tmp/state/until")" "1 2800"
echo "0::/user.slice/user-1000.slice/session-1.scope" >"$tmp/cgroup"
echo "2795.00 1.0" >"$tmp/uptime"
run $gate run id
has "late: only the seconds left" "$(cat "$log")" "RuntimeMaxSec=5s"
run $gate status
check "status" "$out" "unlocked for 0 min 5 s"
echo "2800.00 1.0" >"$tmp/uptime"
run $gate run id
check "over: refused" "$rc" 77
echo "10.00 1.0" >"$tmp/uptime"
run $gate run id
check "a time from an earlier boot: refused" "$rc" 77
echo "1000.00 1.0" >"$tmp/uptime"
FAKE_OWNER=1000 run $gate run id
check "a marker that is not root's: refused" "$rc" 77
echo 'a[$(touch '"$tmp"'/pwned)]' >"$tmp/state/until"
run $gate run id
check "a marker that is no number: refused, not evaluated" "$rc $([ -e "$tmp/pwned" ] && echo pwned)" "77 "
rm "$tmp/state/until"
echo 2000 >"$tmp/elsewhere"
ln -s "$tmp/elsewhere" "$tmp/state/until"
run $gate run id
check "a marker that is a link: refused" "$rc" 77
run $unlock again
check "unlock replaces a link, not its target" "$(cat "$tmp/elsewhere") $(cat "$tmp/state/until")" "2000 2800"
run $gate lock
run $gate run id
check "locked early: refused" "$rc" 77
run $gate
check "no command: usage" "$rc" 2
FAKE_UID=1000 run $gate status
check "gate without root" "$rc" 1

sha=0123456789abcdef0123456789abcdef01234567
export LS_REMOTE="$sha	refs/heads/main"
run $job
check "job: succeeds" "$rc $(cat "$tmp/rt/rev")" "0 $sha"
has "job: asks for the branch by its full name" "$(cat "$log")" "git ls-remote https://github.com/o/r refs/heads/main"
has "job: applies exactly that commit" "$(cat "$log")" "nix run github:o/r/$sha#system-manager -- switch --flake github:o/r/$sha#h"
run $job --flake /tmp/x
check "job: refuses arguments" "$rc $(cat "$log")" "2 "
for bad in "" "main	refs/heads/main" "$sha
$sha"; do
  LS_REMOTE="$bad" run $job
  check "job: no commit, no switch" "$rc $(grep -c '^nix' "$log" || true)" "1 0"
done
SSHD_RC=1 run $job
check "job: a refused sshd config fails and is not reloaded" "$rc $(grep -c '^systemctl' "$log" || true) $([ -e "$tmp/rt/rev" ] && echo rev)" "1 0 "

export NEW="$tmp/new"
units=".config/systemd/user"
mkdir -p "$NEW/home-files/$units" "$tmp/home/$units"
echo same | tee "$NEW/home-files/$units/claude-rc-p.service" >"$tmp/home/$units/claude-rc-p.service"
# shellcheck disable=SC2016 # expanded by the stub
printf '#!%s\necho "activate $HOME_MANAGER_BACKUP_EXT" >>"$LOG"\n' "$(command -v bash)" >"$NEW/activate"
chmod +x "$NEW/activate"
echo "$sha" >"$tmp/rt/rev"
run $switch
check "host-switch: both halves" "$rc" 0
has "host-switch: starts the job" "$(cat "$log")" "sudo -n /usr/bin/systemctl start olympus-switch.service"
check "host-switch: builds the home, then the system, then starts the job" \
  "$(grep -oE '^(nix build .*(homeConfigurations|systemConfigs)|sudo)' "$log" | sed 's/.*\(homeC\|systemC\|sudo\).*/\1/' | tr '\n' ' ')" "homeC systemC sudo "
has "host-switch: home at the same commit" "$(cat "$log")" "github:o/r/$sha#homeConfigurations.\"u@h\".activationPackage"
has "host-switch: activates" "$(cat "$log")" "activate backup"
SUDO_RC=1 run $switch
check "host-switch: stops when the job fails" "$rc $(grep -c '^activate' "$log" || true)" "1 0"
newer=89abcdef0123456789abcdef0123456789abcdef
echo "$newer" >"$tmp/rt/rev"
run $switch
check "host-switch: main moved, so the home follows the job" "$rc $(grep -c "$newer#homeConfigurations" "$log" || true)" "0 1"
echo "$sha" >"$tmp/rt/rev"
echo old >"$tmp/home/$units/claude-rc-p.service.backup"
run $switch
check "host-switch: a leftover backup file is no change" "$rc" 0
LS_REMOTE="" run $switch
check "host-switch: no commit, no job" "$rc $(grep -c '^sudo' "$log" || true)" "1 0"
echo changed >"$NEW/home-files/$units/claude-rc-p.service"
run $switch
check "host-switch: a changed session service is the owner's" "$rc $(grep -c '^activate' "$log" || true)" "3 0"
echo same >"$NEW/home-files/$units/claude-rc-p.service"
mkdir "$NEW/home-files/$units/claude-rc-p.service.d"
run $switch
check "host-switch: so is a drop-in for it" "$rc" 3
rmdir "$NEW/home-files/$units/claude-rc-p.service.d"
echo new >"$NEW/home-files/$units/codex-rc-p.service"
run $switch
check "host-switch: so is a new one" "$rc" 3
rm "$NEW/home-files/$units/"*-rc-*
run $switch
check "host-switch: and a removed one" "$rc" 3
run $switch now
check "host-switch: refuses arguments" "$rc" 2

run $rootrun ls -l "a b"
has "root-run: through the gate" "$(cat "$log")" "sudo -n /etc/olympus/root-gate run ls -l a b"
run $rootrun --lock
has "root-run --lock" "$(cat "$log")" "root-gate lock"
run $rootrun -x
check "root-run: unknown option" "$rc" 2

# sudo-check: SUDO is a stub that prints $LIST for -l, lets `true` through with $TRUE and answers for root-gate with $GATE.
# shellcheck disable=SC2016 # expanded by the stub
stub fakesudo 'case "$*" in
  "-k -n -l") [ -n "${LIST:-}" ] || exit 1; printf "User t may run:\n    (ALL : ALL) ALL\n    %s\n" "$LIST" ;;
  "-k -n /usr/bin/true") [ -n "${TRUE:-}" ] ;;
  "-k -n /etc/olympus/root-gate status") [ -n "${GATE:-}" ] ;;
  *) echo "unexpected: $*" >>"$LOG"; exit 1 ;;
esac'
# shellcheck disable=SC2016 # expanded by the stub
stub python3 'echo "python3 $*" >>"$LOG"; cat >>"$LOG"; exit "${SEND_RC:-0}"'
export SUDO="$bin/fakesudo" REPORTER=/r.py CONFIG_DIR=/c
sudocheck=home/agent-host/host-root/sudo-check.sh
outcome() { sed 1d "$log" | jq -r .outcome; }
two="/usr/bin/systemctl start olympus-switch.service, /etc/olympus/root-gate"
export GATE=1
LIST="(root) NOPASSWD: $two" run $sudocheck
check "sudo-check: only the two agreed commands" "$rc $(outcome)" "0 ok"
has "sudo-check: sent as this host's agent" "$(cat "$log")" "python3 /r.py --config-dir /c"
LIST="(root) NOPASSWD: $two" TRUE=1 run $sudocheck
check "sudo-check: sudo true works" "$rc $(outcome)" "0 failed"
for more in "(ALL : ALL) NOPASSWD: ALL" "(root) NOPASSWD: $two, /usr/bin/bash" "(daemon) NOPASSWD: ALL" \
  "(ALL : ALL) NOPASSWD: /etc/olympus/root-gate" "(root) NOPASSWD: $two, /etc/olympus/root-unlock" \
  "(ALL : ALL) NOPASSWD: ALL, NOSETENV: PASSWD: /usr/bin/true" "(root) PASSWD: /usr/bin/ls, NOPASSWD: /usr/bin/cat" \
  "(root) SETENV: NOPASSWD: $two" "(root) NOPASSWD: /usr/bin/systemctl"; do
  LIST="$(printf '(root) NOPASSWD: %s\n    %s' "$two" "$more")" run $sudocheck
  check "sudo-check: open: $more" "$(outcome)" failed
done
LIST="(ALL : ALL) NOPASSWD: ALL" run $sudocheck
has "sudo-check: names what is open, without the word that gets it hidden" "$(cat "$log")" "no password needed for: (ALL : ALL) ALL"
run $sudocheck
check "sudo-check: no list, so no ok" "$(outcome)" attention
LIST="(root) NOPASSWD: /etc/olympus/root-gate" run $sudocheck
check "sudo-check: the switch job's exception is missing" "$(outcome)" attention
GATE="" LIST="(root) NOPASSWD: $two" run $sudocheck
check "sudo-check: root-gate does not answer" "$(outcome)" attention
LIST="(root) NOPASSWD: $two" SEND_RC=1 run $sudocheck
check "sudo-check: a report not sent fails the unit" "$rc" 1

[ "$fail" = 0 ] && echo "all passed"
exit "$fail"
