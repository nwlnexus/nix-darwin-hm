# Put the hand-placed work 1Password token into ~/projects/work/.env.
# Activation script for home/apps/1password.nix (wrapped by writeShellApplication: bash, set -euo pipefail).
#
#   work-env-token <token file> <env file> <op-secrets manifest>
#
# The token file (d.apps.onepassword.tokenFiles.work) holds the raw service-account token and is the only source of
# it: nothing is read from 1Password. Only the OP_SERVICE_ACCOUNT_TOKEN line of the env file is owned here; every
# other line stays. The token is never printed and never put on a command line (bash builtins only).
# Fail-soft: with a missing or malformed token file the env file is left as it is, with a warning, exit status 0.

warn() { printf 'work-env-token: warning: %s\n' "$*" >&2; }
info() { printf 'work-env-token: %s\n' "$*" >&2; }

if [ $# -ne 3 ]; then
  echo "usage: work-env-token <token file> <env file> <op-secrets manifest>" >&2
  exit 2
fi
token_file="$1" env_file="$2" manifest="$3"
umask 077
tmp=""
trap '[ -z "$tmp" ] || rm -f "$tmp"' EXIT

# Earlier switches rendered the env file through op-secrets, which deletes files it no longer manages. Make it
# forget this one first, so that its orphan cleanup does not remove what is written here.
if [ -f "$manifest" ] && jq -e 'has("work-env")' "$manifest" >/dev/null 2>&1; then
  tmp=$(mktemp "$manifest.XXXXXX")
  jq 'del(."work-env")' "$manifest" >"$tmp"
  mv -f "$tmp" "$manifest"
  tmp=""
fi

if [ ! -f "$token_file" ]; then
  warn "$token_file does not exist; $env_file left as it is. Put the work service-account token there (mode 0600) and switch again"
  exit 0
fi
if [ ! -r "$token_file" ]; then
  warn "$token_file is not readable; $env_file left as it is"
  exit 0
fi
case "$(stat -c %a "$token_file")" in
*00) ;;
*)
  if chmod go-rwx "$token_file"; then
    warn "$token_file was open to other users; now restricted to its owner"
  else
    warn "$token_file is open to other users and could not be restricted"
  fi
  ;;
esac

token=$(<"$token_file")
token="${token#"${token%%[![:space:]]*}"}"
token="${token%"${token##*[![:space:]]}"}"
# The env file is sourced by shells, so nothing but a bare token may reach it.
if [[ ! "$token" =~ ^ops_[A-Za-z0-9_+/=-]+$ ]]; then
  warn "$token_file does not hold one raw service-account token (ops_...); $env_file left as it is"
  exit 0
fi

if [ -L "$env_file" ] || { [ -e "$env_file" ] && [ ! -f "$env_file" ]; }; then
  warn "$env_file is not a regular file; skipped"
  exit 0
fi
mkdir -p "$(dirname "$env_file")"
tmp=$(mktemp "$env_file.XXXXXX")
if [ -f "$env_file" ]; then
  # grep exits 1 when no other line is left, which is fine; anything above is a real error.
  grep -vE '^[[:space:]]*(export[[:space:]]+)?OP_SERVICE_ACCOUNT_TOKEN=' "$env_file" >"$tmp" || [ $? -eq 1 ]
fi
printf 'OP_SERVICE_ACCOUNT_TOKEN="%s"\n' "$token" >>"$tmp"

if [ -f "$env_file" ] && cmp -s "$tmp" "$env_file"; then
  chmod 600 "$env_file"
  exit 0
fi
chmod 600 "$tmp"
mv -f "$tmp" "$env_file"
tmp=""
info "OP_SERVICE_ACCOUNT_TOKEN in $env_file updated from $token_file; running services keep the old value until restarted"
