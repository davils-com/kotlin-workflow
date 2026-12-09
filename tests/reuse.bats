#!/usr/bin/env bats

# The lookup of a verdict that an earlier run of the same commit left, against a stand-in for the
# GitHub API. Every case that is not a clean match has to end in "check here".

load helpers

repo=davils-com/library
sha=0123456789abcdef0123456789abcdef01234567
fingerprint=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
other_fingerprint=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

setup() {
  setup_workspace
  fake_gh
  export GITHUB_REPOSITORY="$repo" GITHUB_SHA="$sha" GITHUB_RUN_ID=2000
  export GH_TOKEN=token KW_POLL_SECONDS=0 KW_WAIT_SECONDS=0
  export KW_FINGERPRINT="$fingerprint"
  export KW_WORKFLOW_REPOSITORY=davils-com/kotlin-workflow KW_WORKFLOW_SHA=c0ffee
  export KW_CONFIG
  KW_CONFIG="$(default_config)"
  require ubuntu-latest
  echo '{"id": 2000, "workflow_id": 7}' | gh_answer "repos/$repo/actions/runs/2000"
}

teardown() {
  teardown_workspace
}

reuse() {
  run "$repository_root/actions/check-reuse/reuse.sh"
}

# require <runs-on>... [--reproducible] sets the runners the run of the tag asks for; the first is
# the primary one.
require() {
  local legs='[]' reproducible=false primary=true label
  for label in "$@"; do
    if [ "$label" = "--reproducible" ]; then reproducible=true; continue; fi
    legs="$(jq --compact-output --arg label "$label" --argjson primary "$primary" \
      '. + [{name: $label, "runs-on": $label, primary: $primary}]' <<<"$legs")"
    primary=false
  done
  export KW_REQUIREMENT
  KW_REQUIREMENT="$(jq --null-input --compact-output --argjson legs "$legs" --argjson reproducible "$reproducible" \
    '{legs: $legs, reproducible: $reproducible}')"
}

# runs <json objects of {id, status, branch, event, sha, from}>... answers the runs of the workflow.
runs() {
  jq --null-input --compact-output --arg sha "$sha" --arg repo "$repo" '
    [inputs | {id, status: (.status // "completed"), html_url: "https://github.com/\($repo)/actions/runs/\(.id)",
               head_branch: (.branch // "develop"), head_sha: (.sha // $sha), event: (.event // "push"),
               workflow_id: 7, run_attempt: 1,
               repository: {full_name: $repo}, head_repository: {full_name: (.from // $repo)}}]
    | {total_count: length, workflow_runs: .}' <<<"$*" \
    | gh_answer "repos/$repo/actions/workflows/7/runs" "${CALL:-}"
}

# jobs <run> <name=conclusion>... answers the jobs of a run; a conclusion of - is a job that runs.
# A check leg runs on the label in its name, unless LABELS names others. The job that records the
# verdict is added as a success, unless the list names it or NO_RECORD is set. Every job ran from
# 10:00 to 10:05.
jobs() {
  local run="$1" entries='[]' entry
  shift
  for entry in "$@"; do
    entries="$(jq --compact-output --arg name "Pipeline / ${entry%=*}" --arg conclusion "${entry#*=}" \
      --arg labels "${LABELS:-}" '
      ([$name | capture("[Cc]heck / Check \\((?<label>.*)\\)$") | .label] | first) as $leg
      | . + [{name: $name,
              status: (if $conclusion == "-" then "in_progress" else "completed" end),
              conclusion: (if $conclusion == "-" then null else $conclusion end),
              labels: (if $leg == null then []
                       elif $labels != "" then ($labels | split(","))
                       else [$leg] end),
              started_at: "2026-12-05T10:00:00Z",
              completed_at: (if $conclusion == "-" then null else "2026-12-05T10:05:00Z" end)}]' <<<"$entries")"
  done
  if [ -z "${NO_RECORD:-}" ] && ! jq --exit-status 'any(.[]; .name | endswith("Record the verdict"))' <<<"$entries" >/dev/null; then
    entries="$(jq --compact-output '. + [{name: "Pipeline / Record the verdict", status: "completed", conclusion: "success",
      labels: ["ubuntu-latest"], started_at: "2026-12-05T10:01:00Z", completed_at: "2026-12-05T10:03:00Z"}]' <<<"$entries")"
  fi
  jq --compact-output '{total_count: length, jobs: .}' <<<"$entries" \
    | gh_answer "repos/$repo/actions/runs/$run/jobs" "${CALL:-}"
}

# verdict <run> [jq filter] keeps a verdict of the run as artifact 50<run>, changed by the filter.
# NAME, CREATED, EXPIRED and EXTRA change the artifact.
verdict() {
  local run="$1" filter="${2:-.}" name="${NAME:-check-verdict-$fingerprint}"
  local directory="$workspace/verdict-$run"
  mkdir -p "$directory"
  jq --null-input --arg fingerprint "$fingerprint" --arg sha "$sha" --arg repo "$repo" --argjson run "$run" '
    {schema: "kotlin-workflow/check-verdict/1", result: "success", fingerprint: $fingerprint,
     commit: $sha, repository: $repo, workflow: {repository: "davils-com/kotlin-workflow", commit: "c0ffee"},
     "run-id": $run, "run-attempt": 1, "run-url": "https://github.com/\($repo)/actions/runs/\($run)",
     event: "push", ref: "refs/heads/develop",
     legs: [{name: "ubuntu-latest", "runs-on": "ubuntu-latest", primary: true, result: "success"}],
     reproducible: false, natives: false}' | jq "$filter" >"$directory/verdict.json"
  zip_verdict "$run" ${EXTRA:+"$EXTRA"}
  jq --null-input --compact-output --arg name "$name" --arg sha "$sha" --argjson run "$run" \
    --argjson expired "${EXPIRED:-false}" --arg created "${CREATED:-2026-12-05T10:02:00Z}" \
    '{total_count: 1, artifacts: [{id: ("50\($run)" | tonumber), name: $name, expired: $expired, size_in_bytes: 400,
                                   created_at: $created, workflow_run: {id: $run, head_sha: $sha}}]}' \
    | gh_answer "repos/$repo/actions/runs/$run/artifacts" "${CALL:-}"
}

# zip_verdict <run> [extra file] zips verdict-<run>/verdict.json as the download of its artifact.
zip_verdict() {
  local run="$1" directory="$workspace/verdict-$1"
  shift
  python3 -I -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as archive:
    for path in sys.argv[2:]:
        archive.write(path, arcname=path.rsplit("/", 1)[-1])' \
    "$directory/verdict.zip" "$directory/verdict.json" "$@"
  gh_answer "repos/$repo/actions/artifacts/50$run/zip" "${CALL:-}" <"$directory/verdict.zip"
}

no_artifacts() {
  echo '{"total_count": 0, "artifacts": []}' | gh_answer "repos/$repo/actions/runs/$1/artifacts" "${CALL:-}"
}

green_develop_run() {
  runs '{"id": 1000}'
  jobs 1000 "Check / Plan=skipped" "Check / Check (ubuntu-latest)=success" "Snapshot / Publish the snapshot=success"
  verdict 1000
}

@test "a green check of develop stands for the check of the tag" {
  green_develop_run
  reuse
  [ "$status" -eq 0 ]
  [ "$(output_value reused)" = "true" ]
  [ "$(output_value run-id)" = "1000" ]
  [ "$(output_value run-url)" = "https://github.com/$repo/actions/runs/1000" ]
  [ "$(output_value verdict | jq --raw-output '.fingerprint')" = "$fingerprint" ]
  [ "$(output_value verdict | jq --raw-output '.reused')" = "true" ]
  grep -q "Taken from \[run 1000\]" "$GITHUB_STEP_SUMMARY"
  grep -q "$fingerprint" "$GITHUB_STEP_SUMMARY"
}

@test "what is handed on is rebuilt from what was checked, not copied from the artifact" {
  runs '{"id": 1000}'
  jobs 1000 "Check / Check (ubuntu-latest)=success"
  verdict 1000 '.legs += [{name: "| Reproducible build | yes", "runs-on": "x", primary: false}]
                | .reproducible = true | .natives = true | .["created-at"] = "<script>" | .extra = "planted"'
  reuse
  [ "$(output_value reused)" = "true" ]
  [ "$(output_value verdict | jq --compact-output '[.legs[].name]')" = '["ubuntu-latest"]' ]
  [ "$(output_value verdict | jq '.reproducible')" = "false" ]
  [ "$(output_value verdict | jq '.natives, .extra, .["created-at"]' | sort -u)" = "null" ]
  [ "$(output_value verdict | jq --raw-output '.workflow.repository')" = "davils-com/kotlin-workflow" ]
  ! grep -q 'Reproducible build | yes' "$GITHUB_STEP_SUMMARY"
}

@test "a verdict of another fingerprint is refused" {
  runs '{"id": 1000}'
  jobs 1000 "Check / Check (ubuntu-latest)=success"
  verdict 1000 ".fingerprint = \"$other_fingerprint\""
  reuse
  [ "$status" -eq 0 ]
  [ "$(output_value reused)" = "false" ]
  [ -z "$(output_value verdict)" ]
  [[ "$(output_value reason)" == *"another fingerprint"* ]]
}

@test "a run that only verified another check is not waited for" {
  runs '{"id": 1000, "status": "in_progress"}'
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Snapshot / Publish the snapshot=-"
  NAME="check-verdict-$other_fingerprint" verdict 1000
  KW_WAIT_SECONDS=60 KW_POLL_SECONDS=30 reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"verified another check"* ]]
  [ "$(gh_calls "repos/$repo/actions/workflows/7/runs")" = "1" ]
}

@test "a red leg reported by the jobs API is refused although the verdict says success" {
  runs '{"id": 1000}'
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Check / Check (windows-latest)=failure"
  verdict 1000
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"its check of this commit failed: Pipeline / Check / Check (windows-latest)"* ]]
}

@test "a red natives job of the check is refused" {
  runs '{"id": 1000}'
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Check / Natives / Natives (linux-x86_64)=cancelled"
  verdict 1000
  reuse
  [ "$(output_value reused)" = "false" ]
}

@test "a leg that the jobs API does not report as successful is refused" {
  runs '{"id": 1000}'
  jobs 1000 "Check / Plan=skipped"
  verdict 1000
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"no successful check on ubuntu-latest"* ]]
}

@test "a leg is matched by the name and labels of this run, never by a name the verdict gives" {
  require windows-latest
  runs '{"id": 1000}'
  jobs 1000 "Check / Check (ubuntu-latest)=success"
  verdict 1000 '.legs = [{name: "ubuntu-latest", "runs-on": "windows-latest", primary: true}]'
  reuse
  [ "$(output_value reused)" = "false" ]

  : >"$GITHUB_OUTPUT"
  LABELS=ubuntu-latest jobs 1000 "Check / Check (windows-latest)=success"
  verdict 1000 '.legs = [{name: "windows-latest", "runs-on": "windows-latest", primary: true}]'
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"with the labels windows-latest"* ]]
}

@test "a verdict on fewer runners than the tag asks for is refused" {
  require ubuntu-latest windows-latest
  green_develop_run
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"did not check on windows-latest"* ]]
}

@test "a verdict on more runners than the tag asks for counts" {
  require ubuntu-latest
  runs '{"id": 1000}'
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Check / Check (windows-latest)=success" \
    "Check / Reproducible build=success"
  verdict 1000 '.legs += [{name: "windows-latest", "runs-on": "windows-latest", primary: false, result: "success"}] | .reproducible = true'
  reuse
  [ "$(output_value reused)" = "true" ]
}

@test "the primary runner has to be the same" {
  require windows-latest
  runs '{"id": 1000}'
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Check / Check (windows-latest)=success"
  verdict 1000 '.legs += [{name: "windows-latest", "runs-on": "windows-latest", primary: false, result: "success"}]'
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"primary runner was another"* ]]
}

@test "a reproducible build the tag asks for has to be in the verdict and in the jobs" {
  require ubuntu-latest --reproducible
  green_develop_run
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"did not build reproducibly"* ]]

  : >"$GITHUB_OUTPUT"
  verdict 1000 '.reproducible = true'
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"did not build reproducibly"* ]]

  : >"$GITHUB_OUTPUT"
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Check / Reproducible build=success"
  reuse
  [ "$(output_value reused)" = "true" ]
  [ "$(output_value verdict | jq '.reproducible')" = "true" ]
}

@test "a verdict that names another commit, run, result, workflow, event or branch is refused" {
  local filter
  for filter in ".commit = \"fedcba9876543210fedcba9876543210fedcba98\"" '.["run-id"] = 999' \
                '.result = "failure"' '.repository = "someone/else"' '.schema = "other/2"' '.legs = []' \
                '.workflow.commit = "deadbeef"' '.workflow.repository = "evil/kotlin-workflow"' \
                '.event = "pull_request"' '.ref = "refs/tags/develop"' '.ref = "refs/heads/main"'; do
    : >"$GITHUB_OUTPUT"
    runs '{"id": 1000}'
    jobs 1000 "Check / Check (ubuntu-latest)=success"
    verdict 1000 "$filter"
    reuse
    [ "$(output_value reused)" = "false" ]
  done
}

@test "an expired verdict is refused" {
  runs '{"id": 1000}'
  jobs 1000 "Check / Check (ubuntu-latest)=success"
  EXPIRED=true verdict 1000
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"expired"* ]]
}

@test "a verdict that the job recording verdicts did not write is refused" {
  runs '{"id": 1000}'
  NO_RECORD=1 jobs 1000 "Check / Check (ubuntu-latest)=success"
  verdict 1000
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"no successful job that records verdicts wrote it"* ]]

  local created
  for created in 2026-12-05T09:55:00Z 2026-12-05T10:30:00Z garbage; do
    : >"$GITHUB_OUTPUT"
    jobs 1000 "Check / Check (ubuntu-latest)=success"
    CREATED="$created" verdict 1000
    reuse
    [ "$(output_value reused)" = "false" ]
  done

  : >"$GITHUB_OUTPUT"
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Record the verdict=failure"
  verdict 1000
  reuse
  [ "$(output_value reused)" = "false" ]
}

@test "an artifact that holds more than the verdict is refused" {
  runs '{"id": 1000}'
  jobs 1000 "Check / Check (ubuntu-latest)=success"
  echo "planted" >"$workspace/extra.txt"
  EXTRA="$workspace/extra.txt" verdict 1000
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"cannot be read"* ]]
}

@test "a download larger than a verdict is cut off and refused" {
  green_develop_run
  head --bytes=200000 /dev/zero | gh_answer "repos/$repo/actions/artifacts/501000/zip"
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"cannot be read"* ]]
}

@test "only pushes of this commit to develop or main of this repository count" {
  runs '{"id": 1000, "branch": "feature/x"}' '{"id": 1001, "event": "pull_request"}' \
    '{"id": 1002, "from": "fork/library"}' '{"id": 2000}' \
    '{"id": 1003, "sha": "fedcba9876543210fedcba9876543210fedcba98"}'
  local id
  for id in 1000 1001 1002 1003 2000; do
    jobs "$id" "Check / Check (ubuntu-latest)=success"
    verdict "$id"
  done
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"no run of this workflow pushed this commit"* ]]
}

@test "the check of main counts as well as the check of develop" {
  runs '{"id": 1500, "branch": "main"}'
  jobs 1500 "Check / Check (ubuntu-latest)=success"
  verdict 1500 '.ref = "refs/heads/main"'
  reuse
  [ "$(output_value reused)" = "true" ]
  [ "$(output_value run-id)" = "1500" ]
}

@test "a run that failed its check of the commit contradicts a green verdict of another" {
  runs '{"id": 1000}' '{"id": 1100, "branch": "main"}'
  jobs 1000 "Check / Check (ubuntu-latest)=success"
  verdict 1000
  jobs 1100 "Check / Check (ubuntu-latest)=failure"
  no_artifacts 1100
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"actions/runs/1100: its check of this commit failed"* ]]
}

@test "a later good run wins over an earlier one without a verdict" {
  runs '{"id": 1000}' '{"id": 1100, "branch": "main"}'
  jobs 1000 "Check / Check (ubuntu-latest)=success"
  no_artifacts 1000
  jobs 1100 "Check / Check (ubuntu-latest)=success"
  verdict 1100 '.ref = "refs/heads/main"'
  reuse
  [ "$(output_value reused)" = "true" ]
  [ "$(output_value run-id)" = "1100" ]
}

@test "a check that still runs is waited for, and its verdict counts once it is there" {
  CALL=1 runs '{"id": 1000, "status": "in_progress"}'
  CALL=1 jobs 1000 "Check / Check (ubuntu-latest)=-"
  runs '{"id": 1000, "status": "in_progress"}'
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Snapshot / Publish the snapshot=-"
  verdict 1000
  KW_WAIT_SECONDS=5 KW_POLL_SECONDS=1 reuse
  [ "$(output_value reused)" = "true" ]
  [ "$(gh_calls "repos/$repo/actions/workflows/7/runs")" = "2" ]
}

@test "while a check is re-run its old verdict does not count" {
  runs '{"id": 1000, "status": "in_progress"}'
  jobs 1000 "Check / Check (ubuntu-latest)=-"
  verdict 1000
  KW_WAIT_SECONDS=1 KW_POLL_SECONDS=1 reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"still checking"* ]]
}

@test "a verdict that is not recorded yet is waited for" {
  CALL=1 runs '{"id": 1000, "status": "in_progress"}'
  CALL=1 jobs 1000 "Check / Check (ubuntu-latest)=success" "Record the verdict=-"
  CALL=1 no_artifacts 1000
  runs '{"id": 1000, "status": "in_progress"}'
  jobs 1000 "Check / Check (ubuntu-latest)=success"
  verdict 1000
  KW_WAIT_SECONDS=5 KW_POLL_SECONDS=1 reuse
  [ "$(output_value reused)" = "true" ]
}

@test "a check that still runs when the wait is over is checked here" {
  runs '{"id": 1000, "status": "in_progress"}'
  jobs 1000 "Check / Check (ubuntu-latest)=-"
  no_artifacts 1000
  KW_WAIT_SECONDS=2 KW_POLL_SECONDS=1 reuse
  [ "$status" -eq 0 ]
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"still checking"* ]]
  [ "$(gh_calls "repos/$repo/actions/workflows/7/runs")" -ge 2 ]
  grep -q "Checked in this run" "$GITHUB_STEP_SUMMARY"
}

@test "a check that failed while it was waited for ends the wait" {
  CALL=1 runs '{"id": 1000, "status": "in_progress"}'
  CALL=1 jobs 1000 "Check / Check (ubuntu-latest)=-"
  runs '{"id": 1000, "status": "in_progress"}'
  jobs 1000 "Check / Check (ubuntu-latest)=failure"
  no_artifacts 1000
  KW_WAIT_SECONDS=60 KW_POLL_SECONDS=1 reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"its check of this commit failed"* ]]
  [ "$(gh_calls "repos/$repo/actions/workflows/7/runs")" = "2" ]
}

@test "a run without a verdict is checked here" {
  runs '{"id": 1000}'
  jobs 1000 "Check / Check (ubuntu-latest)=success"
  no_artifacts 1000
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"left no verdict"* ]]
}

@test "an API that fails is checked here and never fails the job" {
  rm "$workspace/gh/repos/$repo/actions/runs/2000.answer"
  reuse
  [ "$status" -eq 0 ]
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == "the lookup failed: a call failed at line "* ]]
}

@test "a failing call while a run is judged is checked here" {
  local endpoint
  for endpoint in jobs artifacts; do
    : >"$GITHUB_OUTPUT"
    rm -rf "$workspace/gh" "$workspace/gh-count"
    echo '{"id": 2000, "workflow_id": 7}' | gh_answer "repos/$repo/actions/runs/2000"
    green_develop_run
    echo 1 >"$workspace/gh/repos/$repo/actions/runs/1000/$endpoint.exit"
    reuse
    [ "$status" -eq 0 ]
    [ "$(output_value reused)" = "false" ]
    [[ "$(output_value reason)" == "the lookup failed"* ]]
  done
}

@test "a list whose pages do not add up is checked here" {
  green_develop_run
  jq --compact-output '.total_count = 150' "$workspace/gh/repos/$repo/actions/runs/1000/jobs.answer" >"$workspace/jobs"
  mv "$workspace/jobs" "$workspace/gh/repos/$repo/actions/runs/1000/jobs.answer"
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == "the lookup failed"* ]]
}

@test "a fingerprint that is no SHA-256 or a run without its kotlin-workflow is checked here" {
  green_develop_run
  KW_FINGERPRINT="" reuse
  [ "$status" -eq 0 ]
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"no SHA-256"* ]]
  : >"$GITHUB_OUTPUT"
  KW_FINGERPRINT="../../etc" reuse
  [ "$(output_value reused)" = "false" ]
  : >"$GITHUB_OUTPUT"
  KW_WORKFLOW_SHA="" reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"does not name its kotlin-workflow"* ]]
}

@test "a verdict that check-verdict wrote is one the lookup accepts" {
  require ubuntu-latest windows-latest --reproducible
  export GITHUB_RUN_ID=1000 GITHUB_RUN_ATTEMPT=1 GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/develop
  export KW_MATRIX='[{"name": "ubuntu-latest", "runs-on": "ubuntu-latest", "primary": true},
                     {"name": "windows-latest", "runs-on": "windows-latest", "primary": false}]'
  export KW_DIRECTORY="$workspace/written"
  KW_CONFIG="$(jq --compact-output '.check.reproducible.enabled = true | .run = {"native-stages": []}' <<<"$KW_CONFIG")" \
    run "$repository_root/actions/check-verdict/write.sh"
  [ "$status" -eq 0 ]
  [ "$(output_value name)" = "check-verdict-$fingerprint" ]
  grep -q "This run verified" "$GITHUB_STEP_SUMMARY"
  written="$(cat "$workspace/written/verdict.json")"
  [ "$(output_value verdict)" = "$(jq --compact-output '.' <<<"$written")" ]

  export GITHUB_RUN_ID=2000
  runs '{"id": 1000}'
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Check / Check (windows-latest)=success" \
    "Check / Reproducible build=success"
  verdict 1000
  cp "$workspace/written/verdict.json" "$workspace/verdict-1000/verdict.json"
  zip_verdict 1000
  : >"$GITHUB_OUTPUT"
  reuse
  [ "$(output_value reused)" = "true" ]
  [ "$(output_value verdict | jq --raw-output '.["run-url"]')" = "https://github.com/$repo/actions/runs/1000" ]
}

# optional_verdict <macOS job conclusion> writes the verdict of run 1000 with an optional macOS leg;
# a conclusion of none leaves the jobs of the run unreadable.
optional_verdict() {
  export GITHUB_RUN_ID=1000 GITHUB_RUN_ATTEMPT=1 KW_RUN_ATTEMPT=1 GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main
  export KW_MATRIX='[{"name": "ubuntu-latest", "runs-on": "ubuntu-latest", "primary": true, "optional": false},
                     {"name": "macos-latest", "runs-on": "macos-latest", "primary": false, "optional": true}]'
  export KW_DIRECTORY="$workspace/written"
  [ "$1" = none ] || jq --null-input --compact-output --arg conclusion "$1" '{total_count: 2, jobs: [
      {name: "Pipeline / Check / Check (ubuntu-latest)", status: "completed", conclusion: "success"},
      {name: "Pipeline / Optional check / Check (macos-latest)", status: "completed", conclusion: $conclusion}]}' \
    | gh_answer "repos/$repo/actions/runs/1000/attempts/1/jobs"
  KW_CONFIG="$(jq --compact-output '.run = {"native-stages": []}' <<<"$KW_CONFIG")" \
    run "$repository_root/actions/check-verdict/write.sh"
}

@test "the verdict names an optional leg only when it passed" {
  optional_verdict success
  [ "$status" -eq 0 ]
  [ "$(jq --compact-output '[.legs[].name]' "$workspace/written/verdict.json")" = '["ubuntu-latest","macos-latest"]' ]
  optional_verdict failure
  [ "$status" -eq 0 ]
  [ "$(jq --compact-output '[.legs[].name]' "$workspace/written/verdict.json")" = '["ubuntu-latest"]' ]
  [[ "$output" == *"The optional leg macos-latest did not pass"* ]]
  rm "$workspace/gh/repos/$repo/actions/runs/1000/attempts/1/jobs.answer"
  optional_verdict none
  [ "$status" -eq 0 ]
  [ "$(jq --compact-output '[.legs[].name]' "$workspace/written/verdict.json")" = '["ubuntu-latest"]' ]
  [[ "$output" == *"could not be read"* ]]
}

@test "a tag takes the macOS leg of the optional check of main" {
  require ubuntu-latest macos-latest
  runs '{"id": 1000, "branch": "main"}'
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Optional check / Check (macos-latest)=success"
  verdict 1000 '.ref = "refs/heads/main" | .legs += [{name: "macos-latest", "runs-on": "macos-latest", primary: false, result: "success"}]'
  reuse
  [ "$(output_value reused)" = "true" ]
  : >"$GITHUB_OUTPUT"
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Optional check / Check (macos-latest)=failure"
  reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"no successful check on macos-latest"* ]]
}

@test "a tag waits for the optional legs of a run that still checks on them, and takes them" {
  require ubuntu-latest macos-latest
  CALL=1 runs '{"id": 1000, "branch": "main", "status": "in_progress"}'
  CALL=1 jobs 1000 "Check / Check (ubuntu-latest)=success" "Optional check / Check (macos-latest)=-"
  CALL=1 verdict 1000 '.ref = "refs/heads/main"'
  runs '{"id": 1000, "branch": "main"}'
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Optional check / Check (macos-latest)=success" \
    "Record the verdict with the optional legs=success"
  verdict 1000 '.ref = "refs/heads/main" | .legs += [{name: "macos-latest", "runs-on": "macos-latest", primary: false, result: "success"}]'
  KW_WAIT_SECONDS=5 KW_POLL_SECONDS=1 reuse
  [ "$(output_value reused)" = "true" ]
  [ "$(gh_calls "repos/$repo/actions/workflows/7/runs")" = "2" ]
}

@test "a tag that needs only the required runners takes the verdict while the optional legs run" {
  require ubuntu-latest windows-latest
  runs '{"id": 1000, "branch": "main", "status": "in_progress"}'
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Check / Check (windows-latest)=success" \
    "Optional check / Check (macos-latest)=-"
  verdict 1000 '.ref = "refs/heads/main" | .legs += [{name: "windows-latest", "runs-on": "windows-latest", primary: false, result: "success"}]'
  reuse
  [ "$(output_value reused)" = "true" ]
  [ "$(gh_calls "repos/$repo/actions/workflows/7/runs")" = "1" ]
}

@test "a verdict that misses a runner is not waited for once the optional legs are recorded" {
  require ubuntu-latest macos-latest
  runs '{"id": 1000, "branch": "main", "status": "in_progress"}'
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Optional check / Check (macos-latest)=failure" \
    "Record the verdict with the optional legs=success" "Snapshot / Publish the snapshot=-"
  verdict 1000 '.ref = "refs/heads/main"'
  KW_WAIT_SECONDS=5 KW_POLL_SECONDS=1 reuse
  [ "$(output_value reused)" = "false" ]
  [[ "$(output_value reason)" == *"did not check on macos-latest"* ]]
  [ "$(gh_calls "repos/$repo/actions/workflows/7/runs")" = "1" ]
}

@test "a verdict that the job of the optional legs replaces while it runs is waited for" {
  require ubuntu-latest macos-latest
  CALL=1 runs '{"id": 1000, "branch": "main", "status": "in_progress"}'
  CALL=1 jobs 1000 "Check / Check (ubuntu-latest)=success" "Optional check / Check (macos-latest)=success" \
    "Record the verdict with the optional legs=-"
  CALL=1 CREATED=2026-12-05T10:20:00Z verdict 1000 '.ref = "refs/heads/main" | .legs += [{name: "macos-latest", "runs-on": "macos-latest", primary: false, result: "success"}]'
  runs '{"id": 1000, "branch": "main"}'
  jobs 1000 "Check / Check (ubuntu-latest)=success" "Optional check / Check (macos-latest)=success" \
    "Record the verdict with the optional legs=success"
  verdict 1000 '.ref = "refs/heads/main" | .legs += [{name: "macos-latest", "runs-on": "macos-latest", primary: false, result: "success"}]'
  KW_WAIT_SECONDS=5 KW_POLL_SECONDS=1 reuse
  [ "$(output_value reused)" = "true" ]
  [ "$(gh_calls "repos/$repo/actions/workflows/7/runs")" = "2" ]
}

@test "check-verdict refuses to write a verdict without a fingerprint" {
  export KW_MATRIX='[]' KW_DIRECTORY="$workspace/written"
  KW_FINGERPRINT="" run "$repository_root/actions/check-verdict/write.sh"
  [ "$status" -eq 1 ]
  [ ! -e "$workspace/written/verdict.json" ]
}
