#!/usr/bin/env bash
# Decides whether this run takes the verdict of an earlier run of the same commit instead of
# checking. lookup.sh does the looking; whatever goes wrong there, from the API to a verdict that
# cannot be read, ends here as "check here". This script never fails the job: the safe answer is
# always to check.
#
# Environment: as lookup.sh, plus GITHUB_SERVER_URL.
# Outputs (GITHUB_OUTPUT): reused (true or false), run-id, run-url, verdict (JSON, empty unless
#                          reused), reason

set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"

output="${GITHUB_OUTPUT:-/dev/stdout}"
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"

errors="$(mktemp)"
trap 'rm -f "$errors"' EXIT

result=""
if ! result="$("$here/lookup.sh" 2>"$errors")" \
   || ! jq --exit-status '(.reused | type) == "boolean" and (.reason | type) == "string"' <<<"$result" >/dev/null 2>&1; then
  cat "$errors" >&2
  message="$(sed -n 's/^lookup: //p' "$errors" | head -n 1 | tr -d '\r')"
  result="$(jq --null-input --compact-output --arg reason "the lookup failed${message:+: $message}" \
    '{reused: false, reason: $reason, run: null, verdict: null}')"
else
  cat "$errors" >&2
fi

reused="$(jq --raw-output '.reused' <<<"$result")"
reason="$(jq --raw-output '.reason' <<<"$result")"

if [ "$reused" = "true" ]; then
  run_id="$(jq --raw-output '.run.id' <<<"$result")"
  run_url="$(jq --raw-output '.run.url' <<<"$result")"
  verdict="$(jq --compact-output --arg url "$run_url" '.verdict + {"run-url": $url, reused: true}' <<<"$result")"
  {
    echo "reused=true"
    echo "run-id=$run_id"
    echo "run-url=$run_url"
    echo "verdict=$verdict"
    echo "reason="
  } >>"$output"
  {
    echo "### Check"
    echo
    echo "Taken from [run $run_id]($run_url), which checked this commit on \`$(jq --raw-output '.run.branch' <<<"$result")\`."
    echo
    echo "| | |"
    echo "|---|---|"
    echo "| Fingerprint | \`$(jq --raw-output '.verdict.fingerprint' <<<"$result")\` |"
    echo "| Runners | $(jq --raw-output '[.verdict.legs[].name] | join(", ")' <<<"$result") |"
    echo "| Reproducible build | $(jq --raw-output 'if .verdict.reproducible then "yes" else "no" end' <<<"$result") |"
  } >>"$summary"
  echo "The check of $run_url stands for this run."
else
  {
    echo "reused=false"
    echo "run-id="
    echo "run-url="
    echo "verdict="
    echo "reason=$(tr '\n' ' ' <<<"$reason")"
  } >>"$output"
  {
    echo "### Check"
    echo
    echo "Checked in this run: $reason."
  } >>"$summary"
  echo "Checking in this run: $reason."
fi
exit 0
