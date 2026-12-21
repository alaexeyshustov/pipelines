#!/usr/bin/env bash
# Prints one 1Password secret for nono's `cmd://` credential capture:
#
#   gateway-op-read [--check] [--prefix P] [--basic USER] op://vault/item/field
#
# The service-account token comes from the read-only mount, goes only into op's
# environment and is never printed. nono and `podman exec` run this the same way:
# the wrapper sets everything op needs, because the root filesystem is read-only.
#   --prefix P    refuse (exit 1, print nothing) a value that does not start with P
#   --basic USER  print USER:<value>, the secret HTTP basic auth needs
#   --check       read and validate as usual but print nothing; only the exit status answers
# Values are formatted with the printf builtin, so none reaches a process's argv.

set -euo pipefail

fail() {
  printf 'gateway-op-read: %s\n' "$1" >&2
  exit 1
}

# nono's own proxy password has no business in op's environment.
unset NONO_PROXY_PASS

token_file="${GATEWAY_OP_TOKEN_FILE:-/run/gateway/op-token}"
check=false
prefix=""
basic_user=""
use_basic=false
reference=""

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
    op://*)
      [[ -z "$reference" ]] || fail "only one op:// reference is allowed"
      reference="$1"
      ;;
    *) fail "unexpected argument: $1" ;;
  esac
  shift
done

[[ -n "$reference" ]] || fail "usage: gateway-op-read [--check] [--prefix P] [--basic USER] op://vault/item/field"
[[ -r "$token_file" ]] || fail "cannot read the service-account token at $token_file"
token="$(< "$token_file")"
[[ -n "$token" ]] || fail "the service-account token file is empty"

config_dir="$(mktemp -d /tmp/gateway-op.XXXXXX)"
trap 'rm -rf "$config_dir"' EXIT

value="$(OP_SERVICE_ACCOUNT_TOKEN="$token" OP_CACHE=false OP_CONFIG_DIR="$config_dir" op read --no-newline -- "$reference")" \
  || fail "op could not read $reference"
[[ -n "$value" ]] || fail "$reference is empty"
[[ -z "$prefix" || "$value" == "$prefix"* ]] || fail "$reference does not start with the required prefix $prefix"

if [[ "$check" == true ]]; then
  exit 0
fi
if [[ "$use_basic" == true ]]; then
  printf '%s:%s' "$basic_user" "$value"
else
  printf '%s' "$value"
fi
