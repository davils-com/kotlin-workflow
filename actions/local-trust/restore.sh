#!/usr/bin/env bash
# Puts back the files strip.sh removed the trust rule from, for the job that commits a rewrite of
# them. A file is put back only when it is still exactly what strip.sh left, or when it is named
# with --rewritten because Gradle is about to write it anew from the committed file; any other
# change fails, because putting the file back would lose it and keeping it would delete the rule.
#
# Usage: restore.sh [--rewritten <file>]...
# Environment: RUNNER_TEMP, as for strip.sh

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"
# shellcheck source=../_lib/python.sh
source "$here/../_lib/python.sh"

if [ -z "${RUNNER_TEMP:-}" ]; then
  echo "No RUNNER_TEMP, so strip.sh kept no copies and there is nothing to put back."
  exit 0
fi

find_python
"${python_command[@]}" "$here/local_trust.py" restore --manifest "$RUNNER_TEMP/kotlin-workflow-local-trust" "$@"
