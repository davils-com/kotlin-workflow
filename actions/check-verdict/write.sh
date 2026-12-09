#!/usr/bin/env bash
# Writes the verdict of a green check: which commit, which check, which run, which runners. A
# later run of the same commit takes it instead of checking again, and a release binds it to its
# artifacts. Only a check whose every required job succeeded gets here. An optional leg is named
# only when the jobs API reports its job "Optional check / Check (<leg>)" of this attempt as
# successful; any doubt leaves it out, and a tag then checks on its runner itself.
#
# Environment:
#   KW_CONFIG               the resolved configuration as JSON
#   KW_FINGERPRINT          the fingerprint of the check
#   KW_MATRIX               the runners of the check as JSON, [{name, runs-on, primary, optional}]
#   GH_TOKEN                a token that may read the jobs of this run, for the optional legs
#   KW_WORKFLOW_REPOSITORY  the repository of kotlin-workflow
#   KW_WORKFLOW_SHA         the commit of kotlin-workflow
#   KW_DIRECTORY            where to write verdict.json
#   GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_RUN_ID, GITHUB_RUN_ATTEMPT, GITHUB_SERVER_URL,
#   GITHUB_EVENT_NAME, GITHUB_REF, KW_RUN_ATTEMPT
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

# The legs to name: every required one, and the optional ones whose job passed.
matrix="$KW_MATRIX"
if jq --exit-status 'any(.[]; .optional == true)' <<<"$matrix" >/dev/null; then
  jobs='[]'
  if ! jobs="$(gh api --paginate "repos/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID/attempts/${KW_RUN_ATTEMPT:-1}/jobs?per_page=100" 2>/dev/null \
               | jq --compact-output --slurp '[.[].jobs[]]')"; then
    echo "::warning::The jobs of this run could not be read, so the verdict names no optional leg."
    jobs='[]'
  fi
  matrix="$(jq --compact-output --argjson jobs "$jobs" '
    def quoted: gsub("(?<c>[.+*?^$(){}|\\[\\]\\\\])"; "\\\(.c)");
    map(. as $leg
        | select((.optional != true)
                 or any($jobs[]; (.name | test("(^| / )Optional check / Check \\(\($leg.name | quoted)\\)$"))
                                 and .status == "completed" and .conclusion == "success")))' <<<"$matrix")"
  jq --raw-output --argjson named "$matrix" \
    '.[] | select(.optional == true) | .name as $name | select(any($named[]; .name == $name) | not)
     | "::warning::The optional leg \(.name) did not pass, or got no runner, and the verdict leaves it out: a tag checks on it itself."' \
    <<<"$KW_MATRIX"
fi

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
  --argjson matrix "$matrix" \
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
