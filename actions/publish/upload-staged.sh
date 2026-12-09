#!/usr/bin/env bash
# Uploads a staged release file by file and resumes one that broke off. upload_staged.py does the
# work; see there for the rules.
#
# Environment: KW_STAGING_DIRECTORY, KW_PUBLICATIONS (JSON [{path, artifact, task}]),
#              KW_REPOSITORY_URL, KW_VERSION, KW_RETRIES, KW_BACKOFF_SECONDS, KW_REQUEST_TIMEOUT,
#              KW_MAVEN_USERNAME, KW_MAVEN_PASSWORD, KW_SIGNING_KEY, KW_SIGNING_PASSWORD
# Outputs: a table of the uploaded files in GITHUB_STEP_SUMMARY

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/python.sh
source "$here/../_lib/python.sh"

find_python
"${python_command[@]}" "$here/upload_staged.py"
