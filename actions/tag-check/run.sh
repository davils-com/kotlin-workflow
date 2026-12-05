#!/usr/bin/env bash
# Runs the tasks of check.reuse.tag-tasks the build has, with the version of the tag. A tag changes
# what these tasks see, so a tag runs them even when it takes the check of an earlier run. With
# check.reuse.require-tag-tasks every one of them has to exist.
#
# Environment:
#   KW_CONFIG        the resolved configuration as JSON
#   KW_GITHUB_TOKEN  a token the build reads as GITHUB_TOKEN; empty passes none
# Outputs (GITHUB_OUTPUT): tasks (JSON list of the task paths that ran)

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"

if [ -n "${KW_GITHUB_TOKEN:-}" ]; then export GITHUB_TOKEN="$KW_GITHUB_TOKEN"; fi
unset KW_GITHUB_TOKEN

names="$(jq --raw-output '.check.reuse["tag-tasks"] | join(",")' <<<"$KW_CONFIG")"
arguments=()
while IFS= read -r argument; do
  if [ -n "$argument" ]; then arguments+=("$argument"); fi
done < <(jq --raw-output '.gradle.args[]' <<<"$KW_CONFIG")

cd "$(jq --raw-output '.["working-directory"]' <<<"$KW_CONFIG")"

log="$(mktemp)"
trap 'rm -f "$log"' EXIT

echo "::group::./gradlew kotlinWorkflowTagCheck ($names)"
./gradlew kotlinWorkflowTagCheck --init-script "$here/tag-tasks.init.gradle.kts" \
  "-PkotlinWorkflow.tagTasks=$names" "${arguments[@]}" --no-configuration-cache | tee "$log"
echo "::endgroup::"

tasks="$(sed -n 's/^KW-TAG|//p' "$log" | tr -d '\r' | jq --raw-input --slurp --compact-output 'split("\n") | map(select(length > 0))')"
echo "tasks=$tasks" >>"${GITHUB_OUTPUT:-/dev/stdout}"

missing="$(jq --raw-output --argjson tasks "$tasks" \
  '.check.reuse["tag-tasks"] - [$tasks[] | split(":") | last] | join(", ")' <<<"$KW_CONFIG")"
if [ -n "$missing" ] && [ "$(jq --raw-output '.check.reuse["require-tag-tasks"]' <<<"$KW_CONFIG")" = "true" ]; then
  echo "::error::The build has no task $missing, and check.reuse.require-tag-tasks asks for every task of check.reuse.tag-tasks."
  exit 1
fi

{
  echo "### Tag check"
  echo
  if [ "$(jq 'length' <<<"$tasks")" = "0" ]; then
    echo "The build has none of $names, so the check of this tag would have run none of them either."
  else
    echo "Ran with the version of the tag: $(jq --raw-output 'map("`" + . + "`") | join(", ")' <<<"$tasks")."
  fi
} >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
