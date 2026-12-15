#!/usr/bin/env bash
# Checks that the shell scripts of this repository run on the bash 3.2 of macOS runners, which
# has none of the builtins and expansions that bash 4 and 5 added. A release publishes from
# macos-latest when `publish.runs-on` says so, and a check leg may run there as well.

set -euo pipefail

cd "${KW_ROOT:-$(dirname "${BASH_SOURCE[0]}")/..}"

patterns=(
  '(^|[;&|({[:space:]])(mapfile|readarray|coproc)([[:space:]]|$)'
  'declare[[:space:]]+-[a-zA-Z]*[An]'
  'local[[:space:]]+-[a-zA-Z]*n'
  '\$\{[^}]*(,,|\^\^|@[QEPAaKUuL])\}'
  '\|&[[:space:]]'
  ';;&'
  '\[\[[[:space:]]+-v[[:space:]]'
  'wait[[:space:]]+-n'
  'EPOCHREALTIME|EPOCHSECONDS'
  'shopt[[:space:]]+-s[[:space:]]+(globstar|lastpipe)'
)

status=0
while IFS= read -r file; do
  for pattern in "${patterns[@]}"; do
    matches="$(grep -nE "$pattern" "$file" | grep -vE '^[0-9]+:[[:space:]]*#' || true)"
    if [ -z "$matches" ]; then continue; fi
    while IFS= read -r match; do
      echo "$file:${match%%:*}: needs a bash newer than the 3.2 of macOS: ${match#*:}"
    done <<<"$matches"
    status=1
  done
done < <(find actions scripts -name '*.sh' ! -path scripts/check-portability.sh | sort)

if [ "$status" -eq 0 ]; then echo "Every script runs on bash 3.2."; fi
exit "$status"
