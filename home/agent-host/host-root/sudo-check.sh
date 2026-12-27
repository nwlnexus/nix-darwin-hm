# Daily check that this account, which the agents run as, does not get root from sudo without the owner's password
# (olympus-sdk#1736). It reads sudo's own list and tries sudo as an agent would, and sends the result to Olympus as
# this host's agent: `failed` when anything but the two agreed commands needs no password, `attention` when one of
# those two is missing or the list cannot be read.
#
# Set by ../host-root.nix: SUDO, REPORTER and CONFIG_DIR.
set -euo pipefail

allowed=("/usr/bin/systemctl start olympus-switch.service" "/etc/olympus/root-gate")
open=()
shut=()

# -k: a password typed a moment ago must not count.
if "$SUDO" -k -n /usr/bin/true >/dev/null 2>&1; then open+=("sudo true ran as root without a password"); fi

# sudo lists a user's rules without a password only when one of them needs none. Whatever is not exactly an agreed
# command, a tag or another target user included, counts as open.
seen=""
if list="$(LC_ALL=C "$SUDO" -k -n -l 2>/dev/null)"; then
  while IFS= read -r line; do
    [[ "$line" == *NOPASSWD:* ]] || continue
    rest="${line#"${line%%[![:space:]]*}"}"
    rest="${rest#(root) NOPASSWD: }, "
    while [ -n "$rest" ]; do
      entry="${rest%%, *}"
      rest="${rest#*, }"
      case "$entry" in
        "${allowed[0]}" | "${allowed[1]}") seen+="|$entry|" ;;
        # Without the tag: Olympus takes what follows "PASSWD:" for a password and hides it.
        *) open+=("no password needed for: ${entry//NOPASSWD: /}") ;;
      esac
    done
  done <<<"$list"
fi

if [ "${#open[@]}" -eq 0 ]; then
  for entry in "${allowed[@]}"; do
    [[ "$seen" == *"|$entry|"* ]] || shut+=("not allowed without a password, but should be: $entry")
  done
  "$SUDO" -k -n /etc/olympus/root-gate status >/dev/null 2>&1 || shut+=("root-gate does not answer, so root-run cannot work")
fi

if [ "${#open[@]}" -gt 0 ]; then
  outcome=failed
  title="Agents can use sudo without a password"
elif [ "${#shut[@]}" -gt 0 ]; then
  outcome=attention
  title="sudo: an agreed exception does not work, or the rules cannot be read"
else
  outcome=ok
  title="sudo is closed to agents"
fi
lines=("${open[@]}" "${shut[@]}")
if [ "$outcome" = ok ]; then lines+=("Without a password: only the switch job and root-gate."); else lines+=("What to do: olympus-sdk#1736, step 5."); fi
text="$(printf '%s\n' "${lines[@]}")"
printf '%s: %s\n%s\n' "$outcome" "$title" "$text"

jq -n --arg outcome "$outcome" --arg title "$title" --arg text "$text" \
  --arg due "$(date -u -d '+26 hours' +%Y-%m-%dT%H:%M:%SZ)" \
  '{stream: "sudo-check", key: "sudo", $title, $outcome, next_due: $due, blocks: [{type: "text", $text}]}' |
  python3 "$REPORTER" --config-dir "$CONFIG_DIR"
