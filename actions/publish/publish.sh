#!/usr/bin/env bash
# Uploads publications. The repository token, and the signing key of a release, exist in this one
# step only, under the names the build reads them from. Every task is its own Gradle invocation,
# in order, and the configuration cache stays off so that no secret is written to it.
#
# A snapshot, and a release with release.upload.mode gradle, upload through Gradle, which is tried
# again up to publish.retries times when it fails.
#
# A release with release.upload.mode staged publishes into a directory of the runner instead,
# through the repository KwStaging of staging.init.gradle.kts, with the signing key but without
# the repository token in scope. upload-staged.sh then takes every file up to the repository on its
# own and resumes a release that broke off before.
#
# Environment:
#   KW_CONFIG           the resolved configuration as JSON
#   KW_TASKS            JSON list of upload tasks
#   KW_ARGS             JSON list of arguments of every upload; empty takes gradle.args
#   KW_SNAPSHOT         true publishes a snapshot
#   KW_PUBLICATIONS     JSON [{path, artifact, task}] of the build, for a staged release
#   KW_VERSION          the released version, for a staged release
#   KW_STAGING_DIRECTORY  where a staged release is published to; default build/kotlin-workflow/staging
#                       in the working directory
#   KW_MAVEN_USERNAME, KW_MAVEN_PASSWORD
#   KW_SIGNING_KEY, KW_SIGNING_KEY_ID, KW_SIGNING_PASSWORD   only for a signed release
#   KW_RETRY_DELAY      seconds before the first retry of a Gradle upload, more for each further
#                       one; default 10

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"

setting() {
  jq --raw-output "$1" <<<"$KW_CONFIG"
}

fail() {
  echo "::error::$1"
  exit 1
}

username_env="$(setting '.publish["username-env"]')"
password_env="$(setting '.publish["password-env"]')"

for name in "$username_env" "$password_env"; do
  if ! [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then fail "'$name' is not a valid name for an environment variable."; fi
done

if [ -z "${KW_MAVEN_USERNAME:-}" ] || [ -z "${KW_MAVEN_PASSWORD:-}" ]; then
  fail "The repository token is empty. Pass the secrets MAVEN_USERNAME and MAVEN_PASSWORD, or define them in the environment of this job."
fi

mode=gradle
if [ "${KW_SNAPSHOT:-false}" = "true" ]; then
  if [ "$(setting '.snapshot["kreate-snapshot"]')" = "true" ]; then export KREATE_SNAPSHOT=true; fi
else
  mode="$(setting '.release.upload.mode // "gradle"')"
  if [ "$(setting '.release.sign')" = "true" ]; then
    if [ -z "${KW_SIGNING_KEY:-}" ]; then fail "The signing key is empty. Pass the secret SIGNING_KEY, define it in the environment of this job, or set release.sign to false."; fi
    export ORG_GRADLE_PROJECT_signingInMemoryKey="$KW_SIGNING_KEY"
    export ORG_GRADLE_PROJECT_signingInMemoryKeyId="${KW_SIGNING_KEY_ID:-}"
    export ORG_GRADLE_PROJECT_signingInMemoryKeyPassword="${KW_SIGNING_PASSWORD:-}"
  fi
fi

case "$mode" in
  staged | gradle) ;;
  *) fail "release.upload.mode is '$mode', expected staged or gradle." ;;
esac

# The repository token reaches Gradle only when Gradle uploads.
if [ "$mode" = "gradle" ]; then
  export "$username_env=$KW_MAVEN_USERNAME"
  export "$password_env=$KW_MAVEN_PASSWORD"
fi

arguments=()
while IFS= read -r argument; do
  if [ -n "$argument" ]; then arguments+=("$argument"); fi
done < <(if [ -n "${KW_ARGS:-}" ]; then jq --raw-output '.[]' <<<"$KW_ARGS"; else jq --raw-output '.gradle.args[]' <<<"$KW_CONFIG"; fi)

cd "$(setting '.["working-directory"]')"

tasks=()
while IFS= read -r task; do
  if [ -n "$task" ]; then tasks+=("$task"); fi
done < <(jq --raw-output '.[]' <<<"$KW_TASKS")

if [ "${#tasks[@]}" -eq 0 ]; then
  echo "Nothing left to upload."
  exit 0
fi

if [ "$mode" = "gradle" ]; then
  retries="$(setting '.publish.retries // 0')"
  for task in "${tasks[@]}"; do
    attempt=0
    while true; do
      echo "./gradlew $task"
      if ./gradlew "$task" ${arguments[@]+"${arguments[@]}"} --no-configuration-cache; then break; fi
      if [ "$attempt" -ge "$retries" ]; then fail "$task failed $((attempt + 1)) times."; fi
      attempt=$((attempt + 1))
      echo "::warning::$task failed, trying again ($attempt of $retries)."
      sleep $((attempt * ${KW_RETRY_DELAY:-10}))
    done
  done
  exit 0
fi

repository_name="$(setting '.publish.repository.name')"
staging="${KW_STAGING_DIRECTORY:-$PWD/build/kotlin-workflow/staging}"
rm -rf "$staging"
mkdir -p "$staging"

suffix="To${repository_name}Repository"
for task in "${tasks[@]}"; do
  if [ "${task%"$suffix"}" = "$task" ]; then fail "$task does not upload to the repository $repository_name, so it cannot be staged."; fi
  staged_task="${task%"$suffix"}ToKwStagingRepository"
  echo "./gradlew $staged_task"
  ./gradlew "$staged_task" ${arguments[@]+"${arguments[@]}"} --no-configuration-cache \
    --init-script "$here/staging.init.gradle.kts" "-PkotlinWorkflow.stagingDirectory=$staging"
done

# The signing key is of no use to the upload; only its public part checks an earlier signature.
unset ORG_GRADLE_PROJECT_signingInMemoryKey ORG_GRADLE_PROJECT_signingInMemoryKeyId ORG_GRADLE_PROJECT_signingInMemoryKeyPassword

KW_STAGING_DIRECTORY="$staging" \
  KW_PUBLICATIONS="$(jq --compact-output --argjson tasks "$KW_TASKS" '[.[] | select(.task as $task | $tasks | index($task) != null)]' <<<"${KW_PUBLICATIONS:?KW_PUBLICATIONS is not set}")" \
  KW_REPOSITORY_URL="$(setting '.publish.repository["releases-url"]')" \
  KW_VERSION="${KW_VERSION:?KW_VERSION is not set}" \
  KW_RETRIES="$(setting '.release.upload.retries')" \
  KW_BACKOFF_SECONDS="$(setting '.release.upload["backoff-seconds"]')" \
  KW_THREADS="$(setting '.release.upload.threads')" \
  "$here/upload-staged.sh"
