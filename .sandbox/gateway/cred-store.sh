#!/usr/bin/env bash
# Stores the credentials the host pushes into the gateway's credential tmpfs:
#
#   gateway-cred-store NAME...        stdin: "NAME BASE64" lines, then "END <count>"
#
# `sandbox-network load-credentials` pipes the batch through `podman exec -i`. Only the names given as
# arguments are accepted, each at most once, with valid non-empty base64 that decodes to at most 8 KiB.
# The whole batch is decoded into temporary files inside the credential directory
# (${GATEWAY_CRED_DIR:-/run/creds}, a root-owned mode 700 tmpfs) and renamed into place only when every
# line is good, so a failure changes nothing. A name absent from the push keeps its value. The batch must
# end with "END <count>" matching the lines read, so a truncated stream stores nothing; reading stops at that
# trailer and never waits for EOF. A value containing CR, LF or NUL is refused. No value is printed.
# Runs on bash 3.2 with BSD tools in the tests and bash 5.2 with GNU tools in the gateway.

set -euo pipefail
umask 077
LC_ALL=C
export LC_ALL

fail() {
  printf 'gateway-cred-store: %s\n' "$1" >&2
  exit 1
}

dir="${GATEWAY_CRED_DIR:-/run/creds}"
max_bytes=8192
name_pattern='^[A-Z_][A-Z0-9_]*$'
base64_pattern='^([A-Za-z0-9+/]{4})*([A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$'

(($# >= 1)) || fail "usage: gateway-cred-store NAME..."
allowed=" "
for argument in "$@"; do
  [[ "$argument" =~ $name_pattern ]] || fail "an argument is not a credential name"
  allowed="$allowed$argument "
done

[[ -d "$dir" && ! -L "$dir" ]] || fail "the credential directory is missing or a symlink"
[[ -O "$dir" ]] || fail "the credential directory is not owned by this user"
[[ -n "$(find "$dir" -maxdepth 0 -perm 700)" ]] || fail "the credential directory must have mode 700"

temporaries=()
cleanup() {
  if ((${#temporaries[@]})); then
    rm -f "${temporaries[@]}"
  fi
}
trap cleanup EXIT

names=()
encoded_values=()
seen=" "
trailer=""
while IFS= read -r line || [[ -n "$line" ]]; do
  if [[ "$line" =~ ^END\ [0-9]+$ ]]; then
    trailer="${line#END }"
    break
  fi

  name="${line%% *}"
  [[ "$name" =~ $name_pattern ]] || fail "a batch line has an invalid name"
  [[ "$allowed" == *" $name "* ]] || fail "$name is not an allowed name"
  [[ "$seen" != *" $name "* ]] || fail "$name appears twice in the batch"
  seen="$seen$name "
  encoded="${line#"$name"}"
  encoded="${encoded# }"
  [[ -n "$encoded" ]] || fail "$name has an empty value"
  [[ "$encoded" =~ $base64_pattern ]] || fail "$name is not valid base64"
  names+=("$name")
  encoded_values+=("$encoded")
done

[[ -n "$trailer" ]] || fail "the batch has no END trailer"
((trailer == ${#names[@]})) || fail "the batch has ${#names[@]} entries, not $trailer"

# Decode everything first; nothing is renamed until every value is whole.
targets=()
for index in "${!names[@]}"; do
  name="${names[$index]}"
  temporary="$(mktemp "$dir/.$name.XXXXXX")"
  temporaries+=("$temporary")
  printf '%s' "${encoded_values[$index]}" | base64 -d > "$temporary" 2> /dev/null || fail "$name could not be decoded"
  size="$(wc -c < "$temporary")"
  size=$((size + 0))
  plain="$(tr -d '\000\r\n' < "$temporary" | wc -c)"
  ((size == plain + 0)) || fail "$name contains a carriage return, a line feed or a NUL"
  ((size > 0)) || fail "$name has an empty value"
  ((size <= max_bytes)) || fail "$name is larger than $max_bytes bytes"
  [[ ! -d "$dir/$name" ]] || fail "$name is a directory"
  targets+=("$dir/$name")
done

for index in "${!names[@]}"; do
  mv -f "${temporaries[$index]}" "${targets[$index]}"
done
temporaries=()
