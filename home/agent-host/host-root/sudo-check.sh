# Daily check that this account, which the agents run as, does not get root from sudo without the owner's password
# (olympus-sdk#1736). It tries sudo itself, as an agent would, and sends the result to Olympus as this host's agent:
# `failed` when root is open (Olympus mails that), `attention` when the switch job's or gate's own door is shut.
#
# Set by ../host-root.nix: SUDO, REPORTER and CONFIG_DIR.
set -euo pipefail

open=()
shut=()

# -k: a password typed a moment ago must not count. --version and a missing reason: harmless when they do get through.
if "$SUDO" -k -n /usr/bin/true >/dev/null 2>&1; then open+=("any command: sudo true ran as root without a password"); fi
if "$SUDO" -k -n /usr/bin/rm --version >/dev/null 2>&1; then open+=("sudo rm runs without a password"); fi
# root-unlock ends with 2 when it is called without a reason, so 2 says that sudo let it start.
rc=0
"$SUDO" -k -n /etc/olympus/root-unlock >/dev/null 2>&1 || rc=$?
if [ "$rc" = 0 ] || [ "$rc" = 2 ]; then open+=("root-unlock starts without a password: agents could unlock root themselves"); fi

# The one door that must be open. It also proves that sudo works here at all, so a refusal above is a real one.
gate="$("$SUDO" -k -n /etc/olympus/root-gate status 2>/dev/null)" || gate=""
[ -n "$gate" ] || shut+=("root-gate does not answer through sudo, so the refusals above prove little and root-run cannot work")

if [ "${#open[@]}" -gt 0 ]; then
  outcome=failed
  title="Agents can use sudo without a password"
elif [ "${#shut[@]}" -gt 0 ]; then
  outcome=attention
  title="sudo is closed to agents, but root-gate does not answer"
else
  outcome=ok
  title="sudo is closed to agents"
fi
[ "$outcome" = ok ] || shut+=("What to do: olympus-sdk#1736, step 5.")
echo "$outcome: $title"
text="$(printf '%s\n' "Root gate: ${gate:-no answer}" "${open[@]}" "${shut[@]}")"
printf '%s\n' "$text"

jq -n --arg outcome "$outcome" --arg title "$title" --arg text "$text" \
  --arg due "$(date -u -d '+26 hours' +%Y-%m-%dT%H:%M:%SZ)" \
  '{stream: "sudo-check", key: "sudo", $title, $outcome, next_due: $due, blocks: [{type: "text", $text}]}' |
  python3 "$REPORTER" --config-dir "$CONFIG_DIR"
