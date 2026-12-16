#!/usr/bin/env bash
# Downloads a published release the way a consumer would, without credentials, and checks that
# every file a build needs is there. The artifacts stay in KW_DIRECTORY so that their provenance
# can be verified afterwards.
#
# A publication whose POM says <packaging>pom</packaging>, such as a plugin marker or a BOM, has
# nothing but its POM. Every other one has the artifact its packaging names: a klib for Kotlin/JS,
# Kotlin/Wasm and Kotlin/Native, an AAR or a WAR, and a JAR for every other packaging or none. It
# has a module file as well when Gradle published one.
#
# The publications are downloaded side by side, KW_PARALLEL at a time: one after the other, the
# seven requests of each publication of a large multiplatform release took minutes. Every
# publication is downloaded whatever happened to the others, and the step fails after the last.
#
# Environment: KW_PUBLICATIONS (JSON [{path, artifact, task}]), KW_REPOSITORY_URL, KW_VERSION,
#              KW_SIGNED (true expects an .asc next to every file), KW_DIRECTORY,
#              KW_PARALLEL (publications at a time, 8 by default)

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"

repository="${KW_REPOSITORY_URL:?KW_REPOSITORY_URL is not set}"
version="${KW_VERSION:?KW_VERSION is not set}"
directory="${KW_DIRECTORY:?KW_DIRECTORY is not set}"
signed="${KW_SIGNED:-true}"
parallel="${KW_PARALLEL:-8}"

mkdir -p "$directory"

fetch() {
  local url="$1" target
  target="$directory/$(basename "$url")"
  if ! curl --silent --show-error --location --fail --max-time 120 --output "$target" "$url"; then
    echo "::error::$url is missing from the release."
    exit 1
  fi
  if [ ! -s "$target" ]; then
    echo "::error::$url is empty."
    exit 1
  fi
  echo "found  $url"
}

fetch_with_signature() {
  fetch "$1"
  if [ "$signed" = "true" ]; then fetch "$1.asc"; fi
}

artifact_extension() {
  local packaging
  packaging="$(sed -n 's:.*<packaging>\([^<]*\)</packaging>.*:\1:p' "$1" | head -n 1)"
  case "$packaging" in
    pom) echo "" ;;
    klib | aar | war) echo "$packaging" ;;
    *) echo "jar" ;;
  esac
}

exists() {
  [ "$(curl --silent --show-error --location --output /dev/null --write-out '%{http_code}' --max-time 30 "$1")" = "200" ]
}

# download.sh --publication <path> <artifact> downloads one publication; xargs calls it so.
download_publication() {
  local path="$1" artifact="$2" base extension
  base="$repository/$path/$version/$artifact-$version"

  fetch_with_signature "$base.pom"
  extension="$(artifact_extension "$directory/$artifact-$version.pom")"
  if [ -z "$extension" ]; then return 0; fi

  fetch_with_signature "$base.$extension"
  if exists "$base.module"; then fetch_with_signature "$base.module"; fi
}

if [ "${1:-}" = "--publication" ]; then
  # xargs of GNU runs the command once even without input.
  if [ -n "${2:-}" ]; then download_publication "$2" "$3"; fi
  exit 0
fi

# xargs runs every publication and exits non-zero when any of them failed.
if ! jq --join-output '.[] | .path, "\u0000", .artifact, "\u0000"' <<<"$KW_PUBLICATIONS" \
  | xargs -0 -n 2 -P "$parallel" "$here/download.sh" --publication; then
  echo "::error::The release is incomplete, see the files reported missing above."
  exit 1
fi
