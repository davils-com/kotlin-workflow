#!/usr/bin/env bash
# Sourced by the scripts that publish into a directory of the runner instead of the repository.

staging_init_script="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/staging.init.gradle.kts"

# stage_tasks <repository> <directory> <configuration cache argument> <task>...
#
# Publishes the upload tasks of <repository> into <directory>, through the repository KwStaging of
# staging.init.gradle.kts, in one Gradle invocation: a directory takes the publications in any
# order. The arguments of the array `arguments` of the caller ride along.
stage_tasks() {
  local repository="$1" directory="$2" cache="$3"
  shift 3
  local suffix="To${repository}Repository" staged=() task
  for task in "$@"; do
    if [ "${task%"$suffix"}" = "$task" ]; then
      echo "::error::$task does not upload to the repository $repository, so it cannot be staged."
      return 1
    fi
    staged+=("${task%"$suffix"}ToKwStagingRepository")
  done
  local extra=()
  if [ -n "$cache" ]; then extra+=("$cache"); fi
  echo "./gradlew ${staged[*]}"
  # shellcheck disable=SC2154 # arguments belongs to the caller.
  ./gradlew "${staged[@]}" ${arguments[@]+"${arguments[@]}"} ${extra[@]+"${extra[@]}"} \
    --init-script "$staging_init_script" "-PkotlinWorkflow.stagingDirectory=$directory"
}
