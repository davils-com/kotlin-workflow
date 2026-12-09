#!/usr/bin/env bash
# Takes a snapshot that a job without secrets staged up to the snapshots repository, file by file
# and several at a time. Nothing here starts a build: the repository token meets only the files.
#
# Environment:
#   KW_CONFIG           the resolved configuration as JSON
#   KW_STAGED           the directory of the staged snapshot
#   KW_MAVEN_USERNAME, KW_MAVEN_PASSWORD

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"

setting() {
  jq --raw-output "$1" <<<"$KW_CONFIG"
}

if [ -z "${KW_MAVEN_USERNAME:-}" ] || [ -z "${KW_MAVEN_PASSWORD:-}" ]; then
  echo "::error::The repository token is empty. Pass the secrets MAVEN_USERNAME and MAVEN_PASSWORD, or define them in the environment of this job."
  exit 1
fi

KW_MODE=snapshot \
  KW_STAGING_DIRECTORY="${KW_STAGED:?KW_STAGED is not set}" \
  KW_REPOSITORY_URL="$(setting '.publish.repository["snapshots-url"]')" \
  KW_RETRIES="$(setting '.release.upload.retries')" \
  KW_BACKOFF_SECONDS="$(setting '.release.upload["backoff-seconds"]')" \
  KW_THREADS="$(setting '.release.upload.threads')" \
  "$here/../publish/upload-staged.sh"
