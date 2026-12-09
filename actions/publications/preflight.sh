#!/usr/bin/env bash
# Decides which publications of a release still have to be uploaded.
#
# A release repository refuses to overwrite a file, so a release that failed half way cannot
# simply be run again. Every publication is looked up without credentials and sorted:
#
#   free      nothing of the version exists                   -> its task is returned
#   complete  the version is listed in the metadata           -> skipped
#   partial   the version directory exists, the metadata does not list it
#
# Gradle writes maven-metadata.xml after every file of a publication, so a listed version is a
# finished upload. Any file of the version makes its directory answer, also when an upload broke
# off before the POM, such as in the middle of a klib.
#
# A partial publication is resumed when the upload is staged (KW_UPLOAD_MODE=staged): its task
# is returned, and the staged upload skips every file the repository already holds unchanged and
# refuses one that differs. A direct upload through Gradle cannot resume, so there a partial
# publication stops the release: its version is lost, and only a new version can be released.
#
# Environment: KW_PUBLICATIONS (JSON [{path, artifact, task}]), KW_REPOSITORY_URL, KW_VERSION,
#              KW_UPLOAD_MODE (staged or gradle, default gradle)
# Outputs (GITHUB_OUTPUT): tasks (JSON list, in the order of the publications),
#                          resumed (JSON list of the artifacts whose upload is resumed)

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"

output="${GITHUB_OUTPUT:-/dev/stdout}"
repository="${KW_REPOSITORY_URL:?KW_REPOSITORY_URL is not set}"
version="${KW_VERSION:?KW_VERSION is not set}"
mode="${KW_UPLOAD_MODE:-gradle}"

case "$mode" in
  staged | gradle) ;;
  *)
    echo "::error::The upload mode is '$mode', expected staged or gradle."
    exit 1
    ;;
esac

status_of() {
  curl --silent --show-error --location --output /dev/null --write-out '%{http_code}' --max-time 30 "$1"
}

require_known() {
  case "$1" in
    200 | 404) ;;
    *)
      echo "::error::$2 answered HTTP $1, so the state of the release cannot be decided."
      exit 1
      ;;
  esac
}

is_listed() {
  local metadata
  metadata="$(curl --silent --show-error --location --fail --max-time 30 "$1")"
  grep --quiet --fixed-strings "<version>$version</version>" <<<"$metadata"
}

tasks='[]'
resumed='[]'
partial=""

while IFS=$'\t' read -r path artifact task; do
  if [ -z "$path" ]; then continue; fi

  metadata_url="$repository/$path/maven-metadata.xml"
  directory_url="$repository/$path/$version/"

  metadata_status="$(status_of "$metadata_url")"
  require_known "$metadata_status" "$metadata_url"

  if [ "$metadata_status" = "200" ] && is_listed "$metadata_url"; then
    echo "complete  $artifact $version"
    continue
  fi

  directory_status="$(status_of "$directory_url")"
  require_known "$directory_status" "$directory_url"

  if [ "$directory_status" = "200" ]; then
    if [ "$mode" = "staged" ]; then
      echo "partial   $artifact $version, resumed"
      resumed="$(jq --compact-output --arg artifact "$artifact" '. + [$artifact]' <<<"$resumed")"
      tasks="$(jq --compact-output --arg task "$task" '. + [$task]' <<<"$tasks")"
    else
      echo "partial   $artifact $version"
      partial="$partial $path/$version"
    fi
    continue
  fi

  echo "free      $artifact $version"
  tasks="$(jq --compact-output --arg task "$task" '. + [$task]' <<<"$tasks")"
done < <(jq --raw-output '.[] | [.path, .artifact, .task] | @tsv' <<<"$KW_PUBLICATIONS")

if [ -n "$partial" ]; then
  echo "::error::A previous upload of $version stopped half way, and the repository refuses to overwrite what it holds:$partial. A direct upload cannot resume it, so $version cannot be released any more: release a new version. A staged upload (release.upload.mode: staged) resumes such a release instead."
  exit 1
fi

echo "tasks=$tasks" >>"$output"
echo "resumed=$resumed" >>"$output"
