#!/usr/bin/env bash
# Looks for a run of the same workflow that verified the same commit with the same check, and
# decides whether its verdict can stand in for a check of this run. Called by reuse.sh, which
# treats every failure of this script as "check here": any call that fails, any answer that is
# incomplete or of an unexpected shape, ends this script with an error.
#
# A verdict counts only when every one of these holds:
#   - the run is a push of this repository to the develop or the main branch, of the same commit,
#     of the same workflow file, and is not this run,
#   - no such run reports a failed check job of the commit in its latest attempt, and none of the
#     check jobs of the run is still going,
#   - it kept the artifact check-verdict-<fingerprint>, not expired, of a size a verdict has,
#     created while a job "Record the verdict" or "Record the verdict with the optional legs" of
#     that run ran, which then succeeded,
#   - the verdict in it names this fingerprint, commit, repository, kotlin-workflow, run, event
#     and branch and says success,
#   - it names every runner of this run, with the same name and labels and the same primary one,
#     and the jobs API reports the check job of each of them as successful on those labels; an
#     optional leg of the earlier run counts when its job of the optional check passed,
#   - its reproducible build ran and the jobs API reports it as successful, when this run asks for
#     one.
#
# A run that has not finished is waited for while its verdict misses a runner this run asks for
# and its optional check has not been recorded yet: the verdict of the required runners comes
# first, and the job of the optional legs replaces it once they ended.
#
# What it hands on is rebuilt from what was checked, never copied from the artifact.
#
# Environment:
#   KW_CONFIG               the resolved configuration as JSON
#   KW_FINGERPRINT          the fingerprint of the check of this run
#   KW_REQUIREMENT          the runners and the reproducible build a verdict has to cover, as JSON
#   KW_WORKFLOW_REPOSITORY  the repository of kotlin-workflow of this run
#   KW_WORKFLOW_SHA         the commit of kotlin-workflow of this run
#   KW_WAIT_SECONDS         how long to wait for a run that is still checking;
#                           check.reuse.wait-minutes by default
#   KW_POLL_SECONDS         the first pause between two looks, 30 by default; it doubles up to 120
#   GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_RUN_ID, GH_TOKEN
#
# Prints one JSON object: {reused, reason, run, verdict}. Errors go to standard error, the first
# of them on a line that starts with "lookup: ".

set -Eeuo pipefail
shopt -s inherit_errexit

trap 'echo "lookup: a call failed at line $LINENO" >&2' ERR

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"

fail() {
  echo "lookup: $*" >&2
  exit 1
}

repository="${GITHUB_REPOSITORY:?}"
sha="${GITHUB_SHA:?}"
own_run="${GITHUB_RUN_ID:?}"
fingerprint="${KW_FINGERPRINT:-}"
requirement="${KW_REQUIREMENT:?}"
workflow_repository="${KW_WORKFLOW_REPOSITORY:-}"
workflow_sha="${KW_WORKFLOW_SHA:-}"
poll="${KW_POLL_SECONDS:-30}"
artifact_name="check-verdict-$fingerprint"
# A verdict is a few hundred bytes; anything far larger is not one.
largest_artifact=65536
# The artifact service and the jobs API keep separate clocks.
clock_slack=60
# The jobs that record a verdict: the one of the required runners and the one that adds the
# optional legs.
recorder='(^| / )Record the verdict( with the optional legs)?$'

if ! [[ "$fingerprint" =~ ^[0-9a-f]{64}$ ]]; then fail "the fingerprint '$fingerprint' is no SHA-256"; fi
if ! [[ "$sha" =~ ^[0-9a-f]{40}$ ]]; then fail "the commit '$sha' is no SHA-1"; fi
if [ -z "$workflow_repository" ] || [ -z "$workflow_sha" ]; then fail "the run does not name its kotlin-workflow"; fi
if ! jq --exit-status '(.legs | type) == "array" and (.legs | length) > 0 and (.reproducible | type) == "boolean"' \
     <<<"$requirement" >/dev/null; then
  fail "the requirement names no runner"
fi

wait_seconds="${KW_WAIT_SECONDS:-$(jq --raw-output '.check.reuse["wait-minutes"] * 60' <<<"$KW_CONFIG")}"
develop="$(jq --raw-output '.branches.develop' <<<"$KW_CONFIG")"
main="$(jq --raw-output '.branches.main' <<<"$KW_CONFIG")"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

api() {
  gh api --header "Accept: application/vnd.github+json" --header "X-GitHub-Api-Version: 2022-11-28" "$@"
}

# list <endpoint> <key> prints every entry of every page of a list, and fails when the pages do
# not add up to the total the first page announced.
list() {
  api --paginate "$1" | jq --slurp --compact-output --arg key "$2" '
    if length == 0 or any(.[]; (.[$key] | type) != "array") then error("not a list of \($key)")
    elif ([.[][$key] | length] | add) != .[0].total_count then error("\($key): pages do not add up")
    else [.[][$key][]] end'
}

decision() {
  jq --null-input --compact-output --argjson reused "$1" --arg reason "$2" \
    --argjson run "${3:-null}" --argjson verdict "${4:-null}" \
    '{reused: $reused, reason: $reason, run: $run, verdict: $verdict}'
}

workflow_id="$(api "repos/$repository/actions/runs/$own_run" | jq --raw-output '.workflow_id')"
if ! [[ "$workflow_id" =~ ^[0-9]+$ ]]; then fail "the workflow of run $own_run is unknown"; fi

# Every run of the workflow for this commit that pushed it to develop or to main, newest first.
candidates() {
  list "repos/$repository/actions/workflows/$workflow_id/runs?head_sha=$sha&event=push&per_page=100" workflow_runs \
    | jq --compact-output \
      --arg sha "$sha" --arg repository "$repository" --arg own "$own_run" \
      --arg develop "$develop" --arg main "$main" --arg workflow "$workflow_id" '
        [.[]
         | select((.id | tostring) != $own
                  and .head_sha == $sha
                  and .event == "push"
                  and (.head_branch == $develop or .head_branch == $main)
                  and (.workflow_id | tostring) == $workflow
                  and .repository.full_name == $repository
                  and .head_repository.full_name == $repository)]
        | sort_by(.id) | reverse
        | map({id, status, url: .html_url, branch: .head_branch, attempt: .run_attempt})'
}

# Reads verdict.json out of the zip of an artifact, and nothing else.
read_verdict() {
  python3 -I -c '
import sys, zipfile
with zipfile.ZipFile(sys.argv[1]) as archive:
    if archive.namelist() != ["verdict.json"]:
        sys.exit("the artifact holds more than verdict.json")
    if archive.getinfo("verdict.json").file_size > int(sys.argv[2]):
        sys.exit("verdict.json is too large")
    sys.stdout.write(archive.read("verdict.json").decode("utf-8"))
' "$1" "$largest_artifact"
}

state() {
  jq --null-input --compact-output --arg state "$1" --arg reason "$2" --argjson verdict "${3:-null}" \
    '{state: $state, reason: $reason, verdict: $verdict}'
}

# growing <jobs> succeeds while the verdict of a run may still gain legs: an optional leg still
# runs, or it ran and the job that names the optional legs has not succeeded or failed yet.
growing() {
  jq --exit-status '
    [.[] | select(.name | test("(^| / )Optional check / "))] as $optional
    | [.[] | select(.name | test("(^| / )Record the verdict with the optional legs$"))] as $recorder
    | ($optional | length) > 0
      and (any($optional[]; .status != "completed")
           or ($recorder | length) == 0
           or any($recorder[]; .status != "completed"))' <<<"$1" >/dev/null
}

# Judges one run. Prints {state: reused|pending|refused|failed, reason, verdict}.
judge() {
  local run="$1" id status branch jobs artifacts ours problems verdict zip
  id="$(jq --raw-output '.id' <<<"$run")"
  status="$(jq --raw-output '.status' <<<"$run")"
  branch="$(jq --raw-output '.branch' <<<"$run")"

  jobs="$(list "repos/$repository/actions/runs/$id/jobs?filter=latest&per_page=100" jobs \
    | jq --compact-output '[.[] | {name, status, conclusion, labels: (.labels // []),
                                   started: .started_at, completed: .completed_at}]')"

  local failed
  failed="$(jq --raw-output '[.[] | select((.name | test("(^| / )Check / ")) and .status == "completed"
                                           and .conclusion != "success" and .conclusion != "skipped") | .name]
                             | join(", ")' <<<"$jobs")"
  if [ -n "$failed" ]; then
    state failed "its check of this commit failed: $failed"
    return
  fi
  if jq --exit-status 'any(.[]; (.name | test("(^| / )Check / ")) and .status != "completed")' <<<"$jobs" >/dev/null; then
    state pending "its check has not finished"
    return
  fi

  artifacts="$(list "repos/$repository/actions/runs/$id/artifacts?per_page=100" artifacts)"
  ours="$(jq --compact-output --arg name "$artifact_name" '[.[] | select(.name == $name)]' <<<"$artifacts")"

  if [ "$(jq 'length' <<<"$ours")" = "0" ]; then
    if [ "$status" != "completed" ] \
       && ! jq --exit-status --arg recorder "$recorder" \
              'any(.[]; .name | test($recorder)) and all(.[] | select(.name | test($recorder)); .status == "completed")' \
            <<<"$jobs" >/dev/null; then
      state pending "its verdict is not recorded yet"
    elif jq --exit-status 'any(.[]; .name | startswith("check-verdict-"))' <<<"$artifacts" >/dev/null; then
      state refused "it verified another check"
    else
      state refused "it left no verdict"
    fi
    return
  fi
  if [ "$(jq 'length' <<<"$ours")" != "1" ]; then
    state refused "it holds more than one verdict"
    return
  fi
  ours="$(jq --compact-output '.[0]' <<<"$ours")"

  # The artifact has to come from a job that records verdicts and has to have been created while
  # that job ran: an artifact that another job of the run uploaded or replaced is no verdict.
  problems="$(jq --null-input --raw-output --argjson artifact "$ours" --argjson jobs "$jobs" --arg recorder "$recorder" \
    --arg id "$id" --arg sha "$sha" --argjson largest "$largest_artifact" --argjson slack "$clock_slack" '
    def time: if type == "string" then sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 else null end;
    ($artifact.created_at | time) as $created
    | [if $artifact.expired != false then "the verdict expired" else empty end,
       if ($artifact.workflow_run.id | tostring) != $id then "the verdict belongs to another run" else empty end,
       if $artifact.workflow_run.head_sha != $sha then "the verdict belongs to another commit" else empty end,
       if ($artifact.size_in_bytes | type) != "number" or $artifact.size_in_bytes > $largest
       then "the verdict has no size a verdict has" else empty end,
       if $created == null then "the verdict has no time"
       elif any($jobs[]; (.name | test($recorder)) and .status == "completed"
                         and .conclusion == "success"
                         and (.started | time) != null and (.completed | time) != null
                         and ($created >= (.started | time) - $slack) and ($created <= (.completed | time) + $slack)) | not
       then "no successful job that records verdicts wrote it" else empty end]
    | join("; ")')"
  if [ -n "$problems" ]; then
    # The job that adds the optional legs may have replaced the verdict and not ended yet.
    if [ "$problems" = "no successful job that records verdicts wrote it" ] && [ "$status" != "completed" ] \
       && jq --exit-status --arg recorder "$recorder" 'any(.[]; (.name | test($recorder)) and .status != "completed")' \
            <<<"$jobs" >/dev/null; then
      state pending "its verdict is being recorded"
      return
    fi
    state refused "$problems"
    return
  fi

  zip="$work/verdict-$id.zip"
  { api "repos/$repository/actions/artifacts/$(jq --raw-output '.id' <<<"$ours")/zip" || true; } \
    | head --bytes=$((largest_artifact + 1)) >"$zip"
  if ! verdict="$(read_verdict "$zip" 2>/dev/null)" \
     || ! jq --exit-status 'type == "object"' <<<"$verdict" >/dev/null 2>&1; then
    state refused "its verdict cannot be read"
    return
  fi

  jq --null-input --compact-output \
    --argjson verdict "$verdict" --argjson jobs "$jobs" --argjson requirement "$requirement" --argjson run "$run" \
    --arg fingerprint "$fingerprint" --arg sha "$sha" --arg repository "$repository" --arg id "$id" \
    --arg branch "$branch" --arg workflowRepository "$workflow_repository" --arg workflowSha "$workflow_sha" '
    def quoted: gsub("(?<c>[.+*?^$(){}|\\[\\]\\\\])"; "\\\(.c)");
    def labels: if type == "array" then sort else [.] end;
    def succeeded($pattern; $labels):
      any($jobs[]; (.name | test($pattern)) and .status == "completed" and .conclusion == "success"
                   and ($labels == null or (.labels | sort) == $labels));
    (if ($verdict.legs | type) == "array" then $verdict.legs else [] end) as $legs
    | [if $verdict.schema != "kotlin-workflow/check-verdict/1" then "the verdict has another schema" else empty end,
       if $verdict.result != "success" then "the verdict is no success" else empty end,
       if $verdict.fingerprint != $fingerprint then "the verdict names another fingerprint" else empty end,
       if $verdict.commit != $sha then "the verdict names another commit" else empty end,
       if $verdict.repository != $repository then "the verdict names another repository" else empty end,
       if $verdict.workflow != {repository: $workflowRepository, commit: $workflowSha}
       then "the verdict names another kotlin-workflow" else empty end,
       if ($verdict["run-id"] | tostring) != $id then "the verdict names another run" else empty end,
       if $verdict.event != "push" or $verdict.ref != "refs/heads/\($branch)"
       then "the verdict names another event or branch" else empty end,
       ($requirement.legs[] as $leg
        | ([$legs[] | objects | select(.name == $leg.name and (.["runs-on"] | tojson) == ($leg["runs-on"] | tojson))]
           | first) as $verified
        | if $verified == null then "it did not check on \($leg.name)"
          elif $verified.primary != $leg.primary then "its primary runner was another"
          elif succeeded("(^| / )(Optional check|Check) / Check \\(\($leg.name | quoted)\\)$"; $leg["runs-on"] | labels) | not
          then "the jobs API reports no successful check on \($leg.name) with the labels \($leg["runs-on"] | labels | join(", "))"
          else empty end),
       if $requirement.reproducible
          and ($verdict.reproducible != true or (succeeded("(^| / )Check / Reproducible build$"; null) | not))
       then "it did not build reproducibly" else empty end]
    | if length > 0 then {state: "refused", reason: join("; "), missing: all(.[]; startswith("it did not check on "))}
      else {state: "reused", reason: "",
            verdict: {schema: "kotlin-workflow/check-verdict/1", result: "success",
                      fingerprint: $fingerprint, commit: $sha, repository: $repository,
                      workflow: {repository: $workflowRepository, commit: $workflowSha},
                      "run-id": $run.id, "run-attempt": $run.attempt, "run-url": $run.url,
                      event: "push", ref: "refs/heads/\($branch)",
                      legs: ($requirement.legs | map({name, "runs-on", primary, result: "success"})),
                      reproducible: $requirement.reproducible}} end' \
  | if [ "$status" != "completed" ] && growing "$jobs"; then
      # A verdict that only misses runners may still get them from the job of the optional legs.
      jq --compact-output 'if .state == "refused" and .missing == true
                           then {state: "pending", reason: "its verdict does not name every runner yet: \(.reason)"}
                           else del(.missing) end'
    else
      jq --compact-output 'del(.missing)'
    fi
}

reasons_of() {
  jq --raw-output '[.[] | "\(.url): \(.reason)"] | join("; ")' <<<"$1"
}

deadline=$(($(date +%s) + wait_seconds))
looked=0
while true; do
  runs="$(candidates)"
  looked=$((looked + 1))
  count="$(jq 'length' <<<"$runs")"
  if [ "$count" -eq 0 ]; then
    decision false "no run of this workflow pushed this commit to $develop or $main"
    exit 0
  fi

  judged='[]'
  index=0
  while [ "$index" -lt "$count" ]; do
    run="$(jq --compact-output --argjson index "$index" '.[$index]' <<<"$runs")"
    index=$((index + 1))
    judgement="$(judge "$run")"
    judged="$(jq --compact-output --argjson run "$run" --argjson judgement "$judgement" \
      '. + [$judgement + {run: $run, url: $run.url}]' <<<"$judged")"
  done

  # A run that failed its check of this commit contradicts every verdict: check here.
  if jq --exit-status 'any(.[]; .state == "failed")' <<<"$judged" >/dev/null; then
    decision false "$(reasons_of "$(jq --compact-output '[.[] | select(.state == "failed")]' <<<"$judged")")"
    exit 0
  fi
  reused="$(jq --compact-output '[.[] | select(.state == "reused")] | first // empty' <<<"$judged")"
  if [ -n "$reused" ]; then
    decision true "" "$(jq --compact-output '.run' <<<"$reused")" "$(jq --compact-output '.verdict' <<<"$reused")"
    exit 0
  fi
  if ! jq --exit-status 'any(.[]; .state == "pending")' <<<"$judged" >/dev/null; then
    decision false "$(reasons_of "$judged")"
    exit 0
  fi
  if [ $(($(date +%s) + poll)) -gt "$deadline" ]; then
    decision false "an earlier run was still checking after $((wait_seconds / 60)) minute(s) ($looked look(s)): $(reasons_of "$judged")"
    exit 0
  fi
  sleep "$poll"
  # Fewer calls while a long check runs: the token of the run has a limited budget.
  if [ "$poll" -gt 0 ]; then poll=$((poll * 2 > 120 ? 120 : poll * 2)); fi
done
