#!/usr/bin/env bash
# Prints one secret of a 1Password Environment for nono's `cmd://` credential capture:
#
#   gateway-op-read [--check] [--prefix P] [--basic USER] <environment> <NAME>
#
# op has no per-secret read for Environments, so this lists the whole Environment
# (`op environment secret list --reveal`) and lets jq pick the one secret named NAME.
# Exactly one must match; every other value stays inside the pipe and is never printed.
# The service-account token comes from the read-only mount, goes only into op's
# environment and is never printed. nono and `podman exec` run this the same way:
# the wrapper sets everything op needs, because the root filesystem is read-only.
#   --prefix P    refuse (exit 1, print nothing) a value that does not start with P
#   --basic USER  print USER:<value>, the secret HTTP basic auth needs
#   --check       read and validate as usual but print nothing; only the exit status answers
# Values move only through pipes and the printf builtin, so none reaches a process's argv.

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

usage="usage: gateway-op-read [--check] [--prefix P] [--basic USER] <environment> <NAME>"
((${#positional[@]} == 2)) || fail "$usage"
environment="${positional[0]}"
name="${positional[1]}"
[[ -n "$environment" ]] || fail "$usage"
[[ "$name" =~ ^[A-Z_][A-Z0-9_]*$ ]] || fail "the secret name must look like an environment variable (A-Z, 0-9, _)"
[[ -r "$token_file" ]] || fail "cannot read the service-account token at $token_file"
token="$(< "$token_file")"
[[ -n "$token" ]] || fail "the service-account token file is empty"

config_dir="$(mktemp -d /tmp/gateway-op.XXXXXX)"
trap 'rm -rf "$config_dir"' EXIT

# jq's own errors can quote its input, so they are discarded; every message below
# names only the Environment and NAME.
secrets="$(OP_SERVICE_ACCOUNT_TOKEN="$token" OP_CACHE=false OP_CONFIG_DIR="$config_dir" op environment secret list "$environment" --reveal --format=json)" \
  || fail "op could not read the environment $environment"
select_name='[.[] | select(.name == $name)]'
matches="$(printf '%s' "$secrets" | jq --arg name "$name" "$select_name | length" 2>/dev/null)" \
  || fail "op returned unreadable output for the environment $environment"
[[ "$matches" == 1 ]] || fail "the environment $environment has $matches secrets named $name, expected exactly 1"
value="$(printf '%s' "$secrets" | jq -j --arg name "$name" "$select_name | .[0].value // \"\"" 2>/dev/null)" \
  || fail "could not read $name in the environment $environment"
secrets=""
[[ -n "$value" ]] || fail "$name in the environment $environment is empty"
[[ -z "$prefix" || "$value" == "$prefix"* ]] || fail "$name in the environment $environment does not start with the required prefix $prefix"

if [[ "$check" == true ]]; then
  exit 0
fi
if [[ "$use_basic" == true ]]; then
  printf '%s:%s' "$basic_user" "$value"
else
  printf '%s' "$value"
fi
