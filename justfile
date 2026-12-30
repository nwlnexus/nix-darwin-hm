default:
    @just --list

# `treefmt` is not installed on PATH — it only exists as this flake's
# formatter wrapper (flake.nix `outputsBuilder.formatter`), so go through
# `nix fmt` rather than expecting a bare binary.
# Format the tree (nixfmt via treefmt-nix).
fmt:
    nix fmt

# Works on every machine regardless of whether the repo sits on the boot
# volume (laptop) or on an external drive mounted `noowners` (the desktops,
# where ~/projects symlinks to /Volumes/<drive>/projects). See
# scripts/darwin-rebuild.sh for why a bare `sudo darwin-rebuild switch` fails
# on the external-drive hosts.
# `switch` evaluates as root (sudo), and root has no ssh key, so it cannot
# fetch the private `olympus-sdk` input (git+ssh). Building first as your user
# puts the locked input in the store, so the root evaluation finds it there.
# Rebuild and activate this host. Override the host: `just switch NWL-MBM2`.
switch host="": (build host)
    ./scripts/darwin-rebuild.sh switch {{ host }}

# Uses the same flake reference as `just switch`, so it genuinely warms the
# cache for the subsequent switch (the git and path fetchers hash differently).
# Build this host's system closure without activating it, and without sudo.
build host="":
    ./scripts/darwin-rebuild.sh build {{ host }}

# Dry-run: build this host and report what would change (builds as you first, then needs sudo).
check host="": (build host)
    ./scripts/darwin-rebuild.sh check {{ host }}

# Let ROOT's git open this repo, so `sudo darwin-rebuild switch --flake .`
# works directly and Nix can use its leaner git fetcher instead of the
# `path:` workaround (which copies the whole worktree into the store).
#
# Only needed on hosts where this repo lives on an external drive — macOS
# mounts those `noowners`, and libgit2 then refuses to open the repo as root.
#
# The `-H` is load-bearing: macOS sudo preserves $HOME by default, so without
# it this would write to YOUR git config, which a root rebuild never reads
# (darwin-rebuild resets HOME=~root when euid is 0).
#
# Unverified on these hosts — if a plain `sudo darwin-rebuild switch` still
# fails afterwards, `just switch` keeps working regardless.
# Register this repo as a safe.directory for ROOT's git (external-drive hosts).
git-safe-directory:
    #!/usr/bin/env bash
    set -euo pipefail
    repo="$(pwd -P)"
    if sudo -H git config --global --get-all safe.directory 2>/dev/null | grep -qxF "$repo"; then
      echo "already registered for root: $repo"
      exit 0
    fi
    sudo -H git config --global --add safe.directory "$repo"
    echo "Registered as a safe.directory for root: $repo"
    echo "Written to /var/root/.gitconfig — re-run per host, and after moving the repo."

# Undo git-safe-directory on this host.
git-safe-directory-remove:
    #!/usr/bin/env bash
    set -euo pipefail
    repo="$(pwd -P)"
    sudo -H git config --global --unset-all safe.directory "$(printf '%s' "$repo" | sed 's/[].[^$\\*]/\\&/g')" || true
    echo "Removed root safe.directory entry for: $repo"

# Capture this host's live iTerm2 default profile into the repo template
# (home/apps/iterm2/profile.json). Quit iTerm2 first so prefs are flushed.
export-iterm-profile:
    ./scripts/export-iterm-profile.sh

# Manual SSH key fetch. The work key comes only this way. The personal key is
# normally placed by op-secrets (home-manager activation); its recipe is an
# escape hatch (fresh machine, op-secrets failed, quick re-fetch without a rebuild).
fetch-ssh-keys: fetch-work-ssh-key fetch-personal-ssh-key

# Work SSH key, with your own sign-in to the work 1Password account. Shows the
# fingerprints of both keys; `just fetch-work-ssh-key check` writes nothing.
# Nothing is replaced unless both halves were read and belong together.
fetch-work-ssh-key mode="write":
    #!/usr/bin/env bash
    set -euo pipefail
    umask 077
    mode={{ quote(mode) }}
    case "$mode" in write|check) ;; *) echo "usage: just fetch-work-ssh-key [check]" >&2; exit 2 ;; esac
    key="$HOME/.ssh/gitlab-work-gl"
    item="op://Employee/3hef3bpdxdt4bdl5ptkm5d3jou"
    mkdir -p "$HOME/.ssh"
    tmp="$(mktemp -d "$HOME/.ssh/.fetch.XXXXXX")"
    trap 'rm -rf "$tmp"' EXIT
    work_op() { env -u OP_CONNECT_HOST -u OP_CONNECT_TOKEN -u OP_SERVICE_ACCOUNT_TOKEN op --account=dtlrinc.1password.com read "$1"; }
    work_op "$item/private key?ssh-format=openssh" > "$tmp/key"
    work_op "$item/public key" > "$tmp/key.pub"
    [ "$(ssh-keygen -y -P "" -f "$tmp/key" | cut -d' ' -f1,2)" = "$(cut -d' ' -f1,2 "$tmp/key.pub")" ] || { echo "the two halves in 1Password do not belong together; nothing was changed" >&2; exit 1; }
    echo "in 1Password:   $(ssh-keygen -lf "$tmp/key.pub")"
    if [ -f "$key.pub" ]; then echo "on this Mac:    $(ssh-keygen -lf "$key.pub")"; else echo "on this Mac:    no public key"; fi
    [ "$mode" = write ] || { echo "check only: nothing was changed"; exit 0; }
    chmod 644 "$tmp/key.pub"
    mv "$tmp/key" "$key"
    mv "$tmp/key.pub" "$key.pub"
    echo "work SSH key placed at $key"

# Uses the service-account token in ~/projects/personal/.env — fully
# non-interactive, no 1Password desktop app required.
fetch-personal-ssh-key:
    #!/usr/bin/env bash
    set -euo pipefail
    token="$(grep -E '^OP_SERVICE_ACCOUNT_TOKEN=' ~/projects/personal/.env | head -n1 | cut -d= -f2- | tr -d '"' | tr -d "'")"
    OP_SERVICE_ACCOUNT_TOKEN="$token" op read "op://Private/obvqbmo4u6fxdhrrmb6jq2li5e/private key" > ~/.ssh/id_ed25519_personal
    chmod 600 ~/.ssh/id_ed25519_personal
    OP_SERVICE_ACCOUNT_TOKEN="$token" op read "op://Private/obvqbmo4u6fxdhrrmb6jq2li5e/public key" > ~/.ssh/id_ed25519_personal.pub
    chmod 644 ~/.ssh/id_ed25519_personal.pub
    echo "Personal SSH key placed at ~/.ssh/id_ed25519_personal"

# Materialize the GitHub access token for nix's github: fetcher so ROOT evals
# (sudo darwin-rebuild switch) can fetch private flake inputs. Reads the op-provisioned PAT from
# ~/projects/personal/.env; system/nix.nix `!include`s the resulting file.
# Run once per host (and re-run if the PAT rotates). Requires sudo.
materialize-nix-github-token:
    #!/usr/bin/env bash
    set -euo pipefail
    pat="$(/usr/bin/grep -E '^GITHUB_PERSONAL_ACCESS_TOKEN=' ~/projects/personal/.env | /usr/bin/head -n1 | /usr/bin/cut -d= -f2- | tr -d '"' | tr -d "'")"
    [ -n "$pat" ] || { echo "no GITHUB_PERSONAL_ACCESS_TOKEN in ~/projects/personal/.env (rebuild home-manager first)"; exit 1; }
    printf 'access-tokens = github.com=%s\n' "$pat" | sudo tee /etc/nix/github-token.conf >/dev/null
    sudo chmod 600 /etc/nix/github-token.conf && sudo chown "root:$(id -gn root)" /etc/nix/github-token.conf
    echo "Wrote /etc/nix/github-token.conf (root:wheel 0600)"
    echo
    echo "BOOTSTRAP NOTE: the !include of this file only lands in /etc/nix/nix.conf"
    echo "after a successful switch, so the FIRST rebuild on this host needs the"
    echo "token passed explicitly:"
    echo
    echo '  sudo NIX_CONFIG="$(sudo cat /etc/nix/github-token.conf)" darwin-rebuild switch --flake .'
    echo
    echo "Subsequent rebuilds need no prefix."

# Goes through scripts/darwin-rebuild.sh so it works on the external-drive
# hosts too — a bare `--flake .` fails there under sudo.
# First darwin-rebuild after materialize-nix-github-token (before !include is live).
darwin-rebuild-bootstrap host="":
    #!/usr/bin/env bash
    set -euo pipefail
    if [ ! -f /etc/nix/github-token.conf ]; then
      echo "missing /etc/nix/github-token.conf — run: just materialize-nix-github-token" >&2
      exit 1
    fi
    DARWIN_REBUILD_NIX_CONFIG="$(sudo cat /etc/nix/github-token.conf)" \
      ./scripts/darwin-rebuild.sh switch {{ host }}

# Run the Nix evaluation tests in tests/ (prints failures; [] = all pass)
test:
    #!/usr/bin/env bash
    set -euo pipefail
    out="$(nix eval --impure --json --expr 'import ./tests { }')"
    echo "$out" | jq .
    [ "$out" = "[]" ]

# Print a normalized snapshot of a darwin host's evaluated config.
# With a ref, evaluates that git revision of this repo instead of the working tree.
darwin-snapshot host="nwl-mstudio" ref="":
    #!/usr/bin/env bash
    set -euo pipefail
    if [ -n "{{ ref }}" ]; then
      # The main checkout (not a linked worktree) shares the object store.
      main="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
      src="git+file://$main?rev=$(git rev-parse {{ ref }})"
    else
      src="$(pwd)"
    fi
    nix eval --impure --json --expr \
      "import ./tests/lib/darwin-snapshot.nix { flake = builtins.getFlake \"$src\"; host = \"{{ host }}\"; }" \
      | jq -S .

# Fail (and show the diff) if a darwin host's config differs from ref
check-darwin host="nwl-mstudio" ref="origin/main":
    #!/usr/bin/env bash
    set -euo pipefail
    diff -u <(just darwin-snapshot {{ host }} {{ ref }}) <(just darwin-snapshot {{ host }}) \
      && echo "darwin {{ host }}: unchanged vs {{ ref }}"

# Behaviour tests for the script that removes the old session-contract block from CLAUDE.md (temp files only; no nix needed).
test-claude-contract:
    bash tests/claude-contract.sh

# Behaviour tests for the plugin-declaration merge script (temp copies of settings files; needs jq, no nix).
test-claude-plugin-wire:
    bash tests/claude-plugin-wire.sh

# Behaviour tests for the script that installs enabled plugins a Claude dir is missing (stub claude; needs jq, no nix).
test-claude-plugin-sync:
    bash tests/claude-plugin-sync.sh

# Behaviour tests for the allow-rules/autoMode merge script (temp copies of settings files; needs jq, no nix).
test-claude-settings-wire:
    bash tests/claude-settings-wire.sh

# Behaviour tests for the atlas MCP server wiring script (temp files only; needs jq, no nix; olympus-os W11).
test-claude-atlas-mcp-wire:
    bash tests/claude-atlas-mcp-wire.sh

# Behaviour tests for the idle cargo target dir reaper (temp dirs only; needs bash, find, grep, no nix; #217).
test-cargo-target-reap:
    bash tests/cargo-target-reap.sh

# Behaviour tests for the finished-worktree cargo target reaper (temp git repos with local bare remotes; Linux; needs git, gawk, no nix).
test-worktree-target-reap:
    bash tests/worktree-target-reap.sh

# Behaviour tests for the second-brain clone/pull script (local bare repos; needs git, no nix).
test-second-brain-sync:
    bash tests/second-brain-sync.sh

# Behaviour tests for the telemetry-env merge script (temp copies of settings files; needs jq, no nix).
test-claude-telemetry-wire:
    bash tests/claude-telemetry-wire.sh

# Behaviour tests for the script that puts the work 1Password token into the work tree's .env (temp files only; needs jq, no nix).
test-work-env-token:
    bash tests/work-env-token.sh

# A work-only host evaluates with the private olympus-sdk input unreachable (needs nix and jq; olympus-sdk #691).
test-work-only-private-input:
    bash tests/work-only-private-input.sh

# Behaviour tests for the agent-session launcher (dry runs plus a private tmux server; needs tmux, no nix).
test-claude-agent-session:
    bash tests/claude-agent-session.sh

# Behaviour tests for the CI runner's home wipe (temp dirs only; needs bash and find, no nix; olympus-sdk#1261).
test-ci-runner-wipe:
    bash tests/ci-runner-wipe.sh

# Runs the Macs' exec-record Alloy config against a throwaway receiver, rotations included (needs nix and python3; olympus-sdk#1457).
test-atlas-exec-log:
    bash tests/atlas-exec-log.sh

# The same for a Linux host: a made-up journal, a collector and a real Loki (x86_64-linux; needs nix, curl, jq; olympus-sdk#1656).
test-atlas-exec-log-linux:
    bash tests/atlas-exec-log-linux.sh

# The switch job and the root unlock with stubbed git, nix, sudo and systemd (temp dirs only, no root; olympus-sdk#1736).
test-host-root:
    bash tests/host-root.sh

# Dry walk of install.sh (macOS bootstrap) with stubbed curl/sudo/scutil; no nix needed.
test-install-sh:
    bash tests/install-sh.sh

# The .githooks post-commit/post-merge/post-checkout/post-rewrite hooks do this on their own.
# Refresh the GitNexus index at HEAD (index-only: never rewrites AGENTS.md or skills).
gitnexus-index:
    gitnexus analyze --index-only

# Run only after a gitnexus upgrade changes the template, then commit the result.
# Regenerate the managed GitNexus section in AGENTS.md without volatile counts.
gitnexus-refresh-docs:
    gitnexus analyze --force --no-stats --skip-skills
