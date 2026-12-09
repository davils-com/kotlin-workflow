#!/usr/bin/env bash
# Resolves the configuration of one run and decides which stages it starts.
#
# Environment:
#   KW_CONFIG_FILE    path of the project's configuration file; a missing file is no error
#   KW_CONFIG         inline YAML merged over the file
#   KW_STAGES         comma separated stages that replace the policy of the event
#   KW_DRY_RUN        true runs the release stage without uploading
#   KW_CHANGED_FILES  path of a file listing the changed paths, one per line; empty when unknown
#   KW_EVENT_NAME, KW_REF, KW_REF_NAME, KW_CRON, KW_PR_DRAFT   the event that started the run
#   KW_SHA, KW_REPOSITORY                     the commit and the repository of the run
#   KW_WORKFLOW_REPOSITORY, KW_WORKFLOW_SHA   the repository and the commit of kotlin-workflow;
#                                             without them there is no fingerprint and no reuse
#   KW_IDENTITY_REQUIRED                      true refuses a release without them
#
# Outputs (GITHUB_OUTPUT): config, stages, matrix, required-matrix, optional-matrix, event,
#                          version, fingerprint, requirement, reuse, tag-check

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"

config_file="${KW_CONFIG_FILE:-.github/kotlin-workflow.yml}"
file_json='{}'
if [ -f "$config_file" ]; then
  file_json="$(yq --output-format=json '. // {}' "$config_file")"
fi

inline_json='{}'
if [ -n "${KW_CONFIG:-}" ]; then
  inline_json="$(yq --output-format=json '. // {}' <<<"$KW_CONFIG")"
fi

changed_json='null'
if [ -n "${KW_CHANGED_FILES:-}" ] && [ -f "$KW_CHANGED_FILES" ]; then
  changed_json="$(jq --raw-input --slurp 'split("\n") | map(select(length > 0))' "$KW_CHANGED_FILES")"
fi

defaults_json="$(yq --output-format=json '.' "$here/defaults.yml")"

plan="$(jq --null-input --compact-output \
  --argjson defaults "$defaults_json" \
  --argjson file "$file_json" \
  --argjson inline "$inline_json" \
  --argjson changed "$changed_json" \
  --arg fileName "$config_file" \
  --arg eventName "${KW_EVENT_NAME:-}" \
  --arg ref "${KW_REF:-}" \
  --arg refName "${KW_REF_NAME:-}" \
  --arg cron "${KW_CRON:-}" \
  --arg draft "${KW_PR_DRAFT:-false}" \
  --arg stagesInput "${KW_STAGES:-}" \
  --arg dryRun "${KW_DRY_RUN:-false}" \
  --arg sha "${KW_SHA:-}" \
  --arg repository "${KW_REPOSITORY:-}" \
  --arg workflowRepository "${KW_WORKFLOW_REPOSITORY:-}" \
  --arg workflowSha "${KW_WORKFLOW_SHA:-}" \
  --from-file "$here/plan.jq")"

if jq --exit-status 'has("errors")' <<<"$plan" >/dev/null; then
  jq --raw-output '.errors[] | "::error::" + .' <<<"$plan"
  exit 1
fi

# The fingerprint is the SHA-256 of the canonical JSON of what the check depends on. Empty when
# the run cannot name its commit or its workflow, and then nothing is reused or recorded.
fingerprint=""
if jq --exit-status '.["fingerprint-input"] != null' <<<"$plan" >/dev/null; then
  fingerprint="$(jq --compact-output --join-output '.["fingerprint-input"]' <<<"$plan" | sha256sum | cut -d ' ' -f 1)"
fi
reuse="$(jq --raw-output '.reuse' <<<"$plan")"
if [ -z "$fingerprint" ]; then reuse=false; fi

if [ "${KW_IDENTITY_REQUIRED:-false}" = "true" ] && [ -z "$fingerprint" ] \
   && jq --exit-status '.stages.release' <<<"$plan" >/dev/null; then
  echo "::error::The run cannot name its kotlin-workflow (job.workflow_repository and job.workflow_sha are empty), so a release could not name the check that verified it."
  exit 1
fi

output="${GITHUB_OUTPUT:-/dev/stdout}"
{
  echo "config=$(jq --compact-output '.config' <<<"$plan")"
  echo "stages=$(jq --compact-output '.stages' <<<"$plan")"
  echo "matrix=$(jq --compact-output '.matrix' <<<"$plan")"
  echo "required-matrix=$(jq --compact-output '.["required-matrix"]' <<<"$plan")"
  echo "optional-matrix=$(jq --compact-output '.["optional-matrix"]' <<<"$plan")"
  echo "event=$(jq --raw-output '.event' <<<"$plan")"
  echo "version=$(jq --raw-output '.version' <<<"$plan")"
  echo "fingerprint=$fingerprint"
  echo "requirement=$(jq --compact-output '.requirement' <<<"$plan")"
  echo "reuse=$reuse"
  echo "tag-check=$(jq --raw-output '.["tag-check"]' <<<"$plan")"
} >>"$output"

summary="${GITHUB_STEP_SUMMARY:-/dev/null}"
{
  echo "### Plan"
  echo
  echo "| | |"
  echo "|---|---|"
  echo "| Event | \`$(jq --raw-output '.event' <<<"$plan")\` |"
  echo "| Stages | $(jq --raw-output '[.stages | to_entries[] | select(.value) | .key] | if length == 0 then "none" else join(", ") end' <<<"$plan") |"
  echo "| Runners | $(jq --raw-output '[.matrix[] | if .optional then "\(.name) (optional)" else .name end] | join(", ")' <<<"$plan") |"
  if [ "$(jq '.natives | length' <<<"$plan")" != "0" ]; then
    echo "| Natives | $(jq --raw-output '.natives | join(", ")' <<<"$plan") |"
  fi
  echo "| Gradle cache | $(jq --raw-output '.config.run["cache-mode"]' <<<"$plan") |"
  version="$(jq --raw-output '.version' <<<"$plan")"
  if [ -n "$version" ]; then echo "| Version | \`$version\` |"; fi
  if [ -n "$fingerprint" ]; then echo "| Check fingerprint | \`$fingerprint\` |"; fi
  if [ "$reuse" = "true" ]; then echo "| Check | taken from an earlier run of this commit if one verified it, otherwise run here |"; fi
  reason="$(jq --raw-output '.reason' <<<"$plan")"
  if [ -n "$reason" ]; then echo "| Skipped because | $reason |"; fi
} >>"$summary"
