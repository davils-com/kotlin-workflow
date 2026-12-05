#!/usr/bin/env bash
# Removes the trust rule for local builds of Kreate from every gradle/verification-metadata.xml of
# the checkout before Gradle runs, and fails when any <trust> entry still admits a local build.
# local_trust.py does the work; see there.
#
# The files stay modified in the working tree. Nothing in CI commits them, except the regeneration
# of the dependency records, which puts back exactly the files recorded here (restore.sh).
#
# Environment: KW_CONFIG (the resolved configuration as JSON, for the working directory and the
#              verification file), RUNNER_TEMP (where the copies of the changed files are kept)

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"
# shellcheck source=../_lib/python.sh
source "$here/../_lib/python.sh"

config="${KW_CONFIG:-}"
if [ -z "$config" ]; then config='{}'; fi
working_directory="$(jq --raw-output '.["working-directory"] // "."' <<<"$config")"
verification_file="$(jq --raw-output '.dependencies.verification.file // ""' <<<"$config")"

arguments=(strip --root . --manifest "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/kotlin-workflow-local-trust"
  --build-root "$working_directory"
  --candidate "$working_directory/gradle/verification-metadata.xml")
if [ -n "$verification_file" ]; then
  arguments+=(--candidate "$working_directory/$verification_file")
fi

find_python
"${python_command[@]}" "$here/local_trust.py" "${arguments[@]}"
