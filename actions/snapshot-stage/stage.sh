#!/usr/bin/env bash
# Builds a snapshot into a directory of the runner, without any secret in scope, so that the job
# with the repository token only uploads files after the check and runs no Gradle.
#
#   1. Gradle lists the publications of the projects that publish.tasks name
#      (list-publications.init.gradle.kts), which reaches the included builds of a composite build
#      as well. A list that fails leaves the numbers to start at 1, as below.
#   2. The maven-metadata.xml of each publication and of its snapshot version is read from the
#      snapshots repository, without a token, into the directory. Gradle then counts the build on
#      from the number the repository holds and keeps the snapshots it lists. A repository that
#      cannot be read without a token leaves the numbers to start at 1 again, which a consumer
#      resolves all the same.
#   3. Gradle publishes publish.tasks into the directory through the repository KwStaging.
#
# Environment:
#   KW_CONFIG               the resolved configuration as JSON
#   KW_ARGS                 JSON list of arguments of every invocation; empty takes gradle.args
#   KW_STAGING_DIRECTORY    the directory to publish into, emptied first
#   KW_CONFIGURATION_CACHE  true, false or omit, for the invocation that publishes
# Outputs (GITHUB_OUTPUT): directory

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"
# shellcheck source=../publish/staging.sh
source "$here/../publish/staging.sh"
output="${GITHUB_OUTPUT:-/dev/stdout}"

setting() {
  jq --raw-output "$1" <<<"$KW_CONFIG"
}

staging="${KW_STAGING_DIRECTORY:?KW_STAGING_DIRECTORY is not set}"
rm -rf "$staging"
mkdir -p "$staging"

case "${KW_CONFIGURATION_CACHE:-omit}" in
  true) cache_argument="--configuration-cache" ;;
  false) cache_argument="--no-configuration-cache" ;;
  omit) cache_argument="" ;;
  *)
    echo "::error::KW_CONFIGURATION_CACHE is '${KW_CONFIGURATION_CACHE}', expected true, false or omit."
    exit 1
    ;;
esac

arguments=()
while IFS= read -r argument; do
  if [ -n "$argument" ]; then arguments+=("$argument"); fi
done < <(if [ -n "${KW_ARGS:-}" ]; then jq --raw-output '.[]' <<<"$KW_ARGS"; else setting '.gradle.args[]'; fi)

tasks=()
while IFS= read -r task; do
  if [ -n "$task" ]; then tasks+=("$task"); fi
done < <(setting '.publish.tasks[]')
if [ "${#tasks[@]}" -eq 0 ]; then
  echo "::error::publish.tasks is empty, so there is no snapshot to publish."
  exit 1
fi

repository_name="$(setting '.publish.repository.name')"
repository_url="$(setting '.publish.repository["snapshots-url"]')"
repository_url="${repository_url%/}"

cd "$(setting '.["working-directory"]')"

# 1. The publications, asked of the project of each task of publish.tasks: a task name given at
# the root does not reach the included builds of a composite build, a path does. The task reads
# the project when it runs, so the configuration cache stays off.
listings=()
for task in "${tasks[@]}"; do
  case "$task" in
    -*) ;;
    *:*) listings+=("${task%:*}:kotlinWorkflowPublications") ;;
    *) listings+=("kotlinWorkflowPublications") ;;
  esac
done
unique=()
while IFS= read -r entry; do unique+=("$entry"); done < <(printf '%s\n' "${listings[@]}" | awk '!seen[$0]++')
listings=("${unique[@]}")
listing="$(mktemp)"
trap 'rm -f "$listing"' EXIT
if ! ./gradlew "${listings[@]}" --init-script "$here/../publications/list-publications.init.gradle.kts" \
     -PkotlinWorkflow.repository=KwStaging ${arguments[@]+"${arguments[@]}"} --no-configuration-cache --quiet >"$listing"; then
  echo "::warning::The publications of the build could not be listed (${listings[*]}), so the builds of this snapshot are counted from 1."
  : >"$listing"
fi

# 2. The metadata the repository holds.
# seed <url> <file>: 0 when read or absent, 2 when the repository wants a token.
seed() {
  local status
  mkdir -p "$(dirname "$2")"
  status="$(curl --silent --show-error --location --retry 3 --retry-all-errors --max-time 120 \
    --output "$2.part" --write-out '%{http_code}' "$1" || true)"
  case "${status:-000}" in
    200)
      mv "$2.part" "$2"
      echo "seeded     $1"
      ;;
    404) rm -f "$2.part" ;;
    401 | 403)
      rm -f "$2.part"
      return 2
      ;;
    *)
      rm -f "$2.part"
      echo "::warning::Reading $1 answered ${status:-nothing}; the snapshot counts its build from 1 there."
      ;;
  esac
}

while IFS='|' read -r marker path _ version _; do
  if [ "$marker" != "KW" ]; then continue; fi
  status=0
  seed "$repository_url/$path/maven-metadata.xml" "$staging/$path/maven-metadata.xml" || status=$?
  if [ "$status" -eq 0 ] && [[ "$version" == *-SNAPSHOT ]]; then
    seed "$repository_url/$path/$version/maven-metadata.xml" "$staging/$path/$version/maven-metadata.xml" || status=$?
  fi
  if [ "$status" -eq 2 ]; then
    echo "::warning::$repository_url cannot be read without a token, so the builds of this snapshot are counted from 1."
    break
  fi
done <"$listing"

# 3. The snapshot.
stage_tasks "$repository_name" "$staging" "$cache_argument" "${tasks[@]}"

echo "Staged $(find "$staging" -type f | wc -l | tr -d ' ') files."
echo "directory=$staging" >>"$output"
