#!/usr/bin/env bash
# Prints one credential for nono's `cmd://` credential capture:
#
#   gateway-cred-read [--check] [--prefix P] [--basic USER] <NAME>
#
# It reads ${GATEWAY_CRED_DIR:-/run/creds}/NAME, which gateway-cred-store wrote from the host's push
# (`sandbox-network load-credentials`). The gateway never talks to 1Password.
#   --prefix P    refuse (exit 1, print nothing) a value that does not start with P
#   --basic USER  print USER:<value>, the secret HTTP basic auth needs
#   --check       read and validate as usual but print nothing; only the exit status answers
# The value moves only through the printf builtin, so none reaches a process's argv, and
# nothing goes to stdout on failure or to stderr at all.

set -euo pipefail
LC_ALL=C
export LC_ALL

fail() {
  printf 'gateway-cred-read: %s\n' "$1" >&2
  exit 1
}

dir="${GATEWAY_CRED_DIR:-/run/creds}"
check=false
prefix=""
basic_user=""
use_basic=false
positional=()

while (($#)); do
  case "$1" in
    --check) check=true ;;
    --prefix)
      (($# >= 2)) || fail "--prefix needs a value"
      prefix="$2"
      shift
      ;;
    --basic)
      (($# >= 2)) || fail "--basic needs a user"
      basic_user="$2"
      use_basic=true
      shift
      ;;
    --*) fail "unexpected argument: $1" ;;
    *) positional+=("$1") ;;
  esac
  shift
done

usage="usage: gateway-cred-read [--check] [--prefix P] [--basic USER] <NAME>"
((${#positional[@]} == 1)) || fail "$usage"
name="${positional[0]}"
[[ "$name" =~ ^[A-Z_][A-Z0-9_]*$ ]] || fail "the credential name must look like an environment variable (A-Z, 0-9, _)"

file="$dir/$name"
[[ -f "$file" && -r "$file" ]] || fail "$name is not loaded; run sandbox-network load-credentials"

# read -d '' keeps trailing newlines, which command substitution would strip.
value=""
IFS= read -r -d '' value < "$file" || true
[[ -n "$value" ]] || fail "$name is empty; run sandbox-network load-credentials"
[[ -z "$prefix" || "$value" == "$prefix"* ]] || fail "$name does not start with the required prefix $prefix"

if [[ "$check" == true ]]; then
  exit 0
fi
if [[ "$use_basic" == true ]]; then
  printf '%s:%s' "$basic_user" "$value"
else
  printf '%s' "$value"
fi
