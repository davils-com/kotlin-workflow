#!/usr/bin/env bash
# Writes the verdict of a green check: which commit, which check, which run, which runners. A
# later run of the same commit takes it instead of checking again, and a release binds it to its
# artifacts. Only a check whose every job succeeded gets here.
#
# Environment:
#   KW_CONFIG               the resolved configuration as JSON
#   KW_FINGERPRINT          the fingerprint of the check
#   KW_MATRIX               the runners of the check as JSON
#   KW_WORKFLOW_REPOSITORY  the repository of kotlin-workflow
#   KW_WORKFLOW_SHA         the commit of kotlin-workflow
#   KW_DIRECTORY            where to write verdict.json
#   GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT, GITHUB_SERVER_URL,
#   GITHUB_EVENT_NAME, GITHUB_REF
#
# Outputs (GITHUB_OUTPUT): verdict (JSON), name (of the artifact)

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"

if ! [[ "${KW_FINGERPRINT:-}" =~ ^[0-9a-f]{64}$ ]]; then
  echo "::error::The fingerprint '${KW_FINGERPRINT:-}' is no SHA-256."
  exit 1
fi

run_url="${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID"

verdict="$(jq --null-input --compact-output \
  --arg fingerprint "$KW_FINGERPRINT" \
  --arg commit "$GITHUB_SHA" \
  --arg repository "$GITHUB_REPOSITORY" \
  --arg workflowRepository "${KW_WORKFLOW_REPOSITORY:-}" \
  --arg workflowSha "${KW_WORKFLOW_SHA:-}" \
  --arg runId "$GITHUB_RUN_ID" \
  --arg attempt "${GITHUB_RUN_ATTEMPT:-1}" \
  --arg url "$run_url" \
  --arg event "${GITHUB_EVENT_NAME:-}" \
  --arg ref "${GITHUB_REF:-}" \
  --arg created "$(date --utc +%Y-%m-%dT%H:%M:%SZ)" \
  --argjson matrix "$KW_MATRIX" \
  --argjson config "$KW_CONFIG" '
  {
    schema: "kotlin-workflow/check-verdict/1",
    result: "success",
    fingerprint: $fingerprint,
    commit: $commit,
    repository: $repository,
    workflow: {repository: $workflowRepository, commit: $workflowSha},
    "run-id": ($runId | tonumber),
    "run-attempt": ($attempt | tonumber),
    "run-url": $url,
    event: $event,
    ref: $ref,
    legs: ($matrix | map({name, "runs-on", primary, result: "success"})),
    reproducible: $config.check.reproducible.enabled,
    natives: ($config.run["native-stages"] | index("check") != null),
    "created-at": $created
  }')"

mkdir -p "$KW_DIRECTORY"
jq '.' <<<"$verdict" >"$KW_DIRECTORY/verdict.json"

{
  echo "verdict=$verdict"
  echo "name=check-verdict-$KW_FINGERPRINT"
} >>"${GITHUB_OUTPUT:-/dev/stdout}"

{
  echo "### Verdict"
  echo
  echo "This run verified \`$GITHUB_SHA\` with the check \`$KW_FINGERPRINT\` on $(jq --raw-output '[.legs[].name] | join(", ")' <<<"$verdict")$(jq --raw-output 'if .reproducible then " and built it reproducibly" else "" end' <<<"$verdict")."
  echo "A later run of the same commit with the same check takes this verdict instead of checking again."
} >>"${GITHUB_STEP_SUMMARY:-/dev/null}"
