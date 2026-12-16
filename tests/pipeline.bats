#!/usr/bin/env bats

# The conditions of pipeline.yml that decide whether a commit is published. They are evaluated as
# GitHub would for the results of the jobs they wait for: a check that did not run is no check.

load helpers

workflow="$repository_root/.github/workflows/pipeline.yml"

setup() {
  setup_workspace
}

teardown() {
  teardown_workspace
}

# runs <job> <context as JSON> prints whether the job starts.
runs() {
  python3 -I "$repository_root/tests/expression.py" "$(yq ".jobs.\"$1\".if" "$workflow")" "$2"
}

# context <check> <reuse> <reused> <verdict> <tag-check result> <tag-check planned> [stage]
context() {
  jq --null-input --compact-output \
    --arg check "$1" --arg reuse "$2" --arg reused "$3" --arg verdict "$4" --arg tagCheck "$5" \
    --arg tagPlanned "$6" --arg stage "${7:-release}" '
    {results: {plan: "success", dependencies: "skipped", check: $check, reuse: $reuse,
               verdict: $verdict, "tag-check": $tagCheck, "snapshot-stage": ($ENV.KW_STAGE_RESULT // "success")},
     outputs: {plan: {stages: ({check: true, snapshot: ($stage == "snapshot"), release: ($stage == "release")} | tojson),
                      "tag-check": $tagPlanned, reuse: "true", fingerprint: "f",
                      config: ({run: {event: "tag"}} | tojson)},
               reuse: (if $reused == "" then {} else {"check-reused": $reused} end)}}'
}

@test "a release without a check is no release" {
  [ "$(runs release "$(context skipped skipped '' skipped success true)")" = "false" ]
  [ "$(runs release "$(context skipped skipped '' skipped skipped false)")" = "false" ]
  [ "$(runs snapshot "$(context skipped skipped '' skipped skipped false snapshot)")" = "false" ]
}

@test "a lookup that found nothing, or failed, is no check" {
  [ "$(runs release "$(context skipped success false skipped success true)")" = "false" ]
  [ "$(runs release "$(context skipped failure '' skipped success true)")" = "false" ]
  [ "$(runs release "$(context skipped failure true skipped success true)")" = "false" ]
  [ "$(runs snapshot "$(context skipped success false skipped skipped false snapshot)")" = "false" ]
}

@test "a failed or cancelled check is no check" {
  [ "$(runs release "$(context failure skipped '' skipped success true)")" = "false" ]
  [ "$(runs release "$(context cancelled skipped '' skipped success true)")" = "false" ]
  [ "$(runs snapshot "$(context failure skipped '' skipped skipped false snapshot)")" = "false" ]
}

@test "a green check of this run releases once its verdict is recorded" {
  [ "$(runs release "$(context success skipped '' success success true)")" = "true" ]
  [ "$(runs release "$(context success skipped '' failure success true)")" = "false" ]
  [ "$(runs release "$(context success skipped '' skipped success true)")" = "false" ]
  [ "$(runs snapshot "$(context success skipped '' skipped skipped false snapshot)")" = "true" ]
}

@test "a verdict of an earlier run releases" {
  [ "$(runs release "$(context skipped success true skipped success true)")" = "true" ]
  [ "$(runs snapshot "$(context skipped success true skipped skipped false snapshot)")" = "true" ]
}

@test "a tag releases only after its tag tasks passed" {
  [ "$(runs release "$(context skipped success true skipped failure true)")" = "false" ]
  [ "$(runs release "$(context skipped success true skipped skipped true)")" = "false" ]
  [ "$(runs release "$(context success skipped '' success failure true)")" = "false" ]
  [ "$(runs release "$(context success skipped '' success skipped false)")" = "true" ]
}

@test "the check runs unless an earlier run verified the commit" {
  [ "$(runs check "$(context skipped success true skipped skipped false)")" = "false" ]
  [ "$(runs check "$(context skipped success false skipped skipped false)")" = "true" ]
  [ "$(runs check "$(context skipped skipped '' skipped skipped false)")" = "true" ]
  [ "$(runs check "$(context skipped failure '' skipped skipped false)")" = "true" ]
}

@test "only a green check leaves a verdict" {
  [ "$(runs verdict "$(context success skipped '' skipped skipped false)")" = "true" ]
  [ "$(runs verdict "$(context failure skipped '' skipped skipped false)")" = "false" ]
  [ "$(runs verdict "$(context skipped success true skipped skipped false)")" = "false" ]
}

# gate <results as JSON> <stages as JSON> runs the script of the job Pipeline.
gate() {
  local script="$workspace/gate.sh"
  yq '.jobs.gate.steps[0].run' "$workflow" >"$script"
  KW_RESULTS="$1" KW_STAGES="$2" run bash -e "$script"
}

@test "the pipeline fails when a planned release did not run" {
  gate '{"plan": {"result": "success"}, "check": {"result": "skipped"}, "release": {"result": "skipped"}}' \
    '{"check": true, "release": true}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"release, without a green check behind it"* ]]
}

@test "the pipeline passes a release that ran and stages skipped on purpose" {
  gate '{"plan": {"result": "success"}, "check": {"result": "skipped"}, "reuse": {"result": "success"}, "release": {"result": "success"}, "benchmark": {"result": "skipped"}}' \
    '{"check": true, "release": true, "benchmark": false}'
  [ "$status" -eq 0 ]
  gate '{"plan": {"result": "success"}, "check": {"result": "skipped"}, "snapshot": {"result": "skipped"}}' \
    '{"check": false, "snapshot": false, "benchmark": true}'
  [ "$status" -eq 0 ]
}

@test "the pipeline names a failed stage first" {
  gate '{"plan": {"result": "success"}, "check": {"result": "failure"}, "snapshot": {"result": "skipped"}}' \
    '{"check": true, "snapshot": true}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"Failed: check."* ]]
}

@test "a lookup that failed fails the pipeline only when the check did not run either" {
  gate '{"plan": {"result": "success"}, "reuse": {"result": "failure"}, "check": {"result": "success"}, "verdict": {"result": "success"}, "release": {"result": "success"}}' \
    '{"check": true, "release": true}'
  [ "$status" -eq 0 ]
  gate '{"plan": {"result": "success"}, "reuse": {"result": "failure"}, "check": {"result": "skipped"}, "release": {"result": "skipped"}}' \
    '{"check": true, "release": true}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"Failed: reuse."* ]]
}

@test "a cancelled run publishes nothing" {
  local context
  context="$(context success skipped '' success success true | jq --compact-output '.cancelled = true')"
  [ "$(runs release "$context")" = "false" ]
  [ "$(runs snapshot "$context")" = "false" ]
}

@test "a tag keeps no verdict for later runs" {
  [ "$(yq '.jobs.verdict.steps[0].with.upload' "$workflow")" = "\${{ startsWith(fromJSON(needs.plan.outputs.config).run.event, 'push-') }}" ]
}

@test "the optional check runs beside the check, only when the plan names optional legs" {
  local with without
  with="$(context skipped skipped '' skipped skipped false | jq --compact-output '.outputs.plan["optional-matrix"] = "[{\"name\":\"macos-latest\"}]"')"
  without="$(context skipped skipped '' skipped skipped false | jq --compact-output '.outputs.plan["optional-matrix"] = "[]"')"
  [ "$(runs optional-check "$with")" = "true" ]
  [ "$(runs optional-check "$without")" = "false" ]
  [ "$(runs optional-check "$(jq --compact-output '.outputs.reuse = {"check-reused": "true"}' <<<"$with")")" = "false" ]
  [ "$(yq '.jobs."optional-check".with.optional' "$workflow")" = "true" ]
  [ "$(yq '.jobs.check.with.matrix' "$workflow")" = '${{ needs.plan.outputs.required-matrix }}' ]
  [ "$(yq '.jobs.watchdog.steps[0].with.matrix' "$workflow")" = '${{ needs.plan.outputs.required-matrix }}' ]
  [ "$(yq '.jobs.check.continue-on-error' "$repository_root/.github/workflows/check.yml")" = '${{ inputs.optional }}' ]
}

@test "the optional check starts after the snapshot build, whatever its result" {
  local with
  with="$(context skipped skipped '' skipped skipped false snapshot | jq --compact-output '.outputs.plan["optional-matrix"] = "[{\"name\":\"macos-latest\"}]"')"
  [ "$(yq '.jobs."optional-check".needs | contains(["snapshot-stage"])' "$workflow")" = "true" ]
  [ "$(yq '.jobs."snapshot-stage".needs | contains(["optional-check"])' "$workflow")" = "false" ]
  [ "$(yq '.jobs.check.needs | contains(["snapshot-stage"])' "$workflow")" = "false" ]
  local result
  for result in success failure cancelled skipped; do
    [ "$(runs optional-check "$(jq --compact-output --arg r "$result" '.results["snapshot-stage"] = $r' <<<"$with")")" = "true" ]
  done
}

@test "neither publishing nor the verdict waits for the optional check, the verdict of its legs does" {
  [ "$(yq '.jobs.snapshot.needs | contains(["optional-check"])' "$workflow")" = "false" ]
  [ "$(yq '.jobs.release.needs | contains(["optional-check"])' "$workflow")" = "false" ]
  [ "$(yq '.jobs.verdict.needs | contains(["optional-check"])' "$workflow")" = "false" ]
  [ "$(yq '.jobs.verdict.steps[0].with.matrix' "$workflow")" = '${{ needs.plan.outputs.required-matrix }}' ]
  [ "$(yq '.jobs."optional-verdict".needs | contains(["optional-check", "verdict"])' "$workflow")" = "true" ]
  [ "$(yq '.jobs."optional-verdict".steps[0].with.matrix' "$workflow")" = '${{ needs.plan.outputs.matrix }}' ]
}

@test "the verdict of the optional legs follows a recorded verdict of a push, whatever the optional check did" {
  push="$(context success skipped '' success skipped false \
    | jq --compact-output '.outputs.plan["optional-matrix"] = "[{\"name\":\"macos-latest\"}]"
                           | .outputs.plan.config = ({run: {event: "push-main"}} | tojson)')"
  [ "$(runs optional-verdict "$push")" = "true" ]
  [ "$(runs optional-verdict "$(jq --compact-output '.results["optional-check"] = "failure"' <<<"$push")")" = "true" ]
  [ "$(runs optional-verdict "$(jq --compact-output '.results.verdict = "skipped"' <<<"$push")")" = "false" ]
  [ "$(runs optional-verdict "$(jq --compact-output '.outputs.plan["optional-matrix"] = "[]"' <<<"$push")")" = "false" ]
  [ "$(runs optional-verdict "$(jq --compact-output '.outputs.plan.config = ({run: {event: "tag"}} | tojson)' <<<"$push")")" = "false" ]
}

@test "a verdict of the optional legs that failed leaves the pipeline green with a warning" {
  gate '{"plan": {"result": "success"}, "check": {"result": "success"}, "optional-check": {"result": "success"}, "verdict": {"result": "success"}, "optional-verdict": {"result": "failure"}}' \
    '{"check": true}'
  [ "$status" -eq 0 ]
  [[ "$output" == *"The verdict with the optional legs was not recorded"* ]]
}

@test "a red optional check leaves the pipeline green with a warning" {
  gate '{"plan": {"result": "success"}, "check": {"result": "success"}, "optional-check": {"result": "failure"}, "verdict": {"result": "success"}, "snapshot": {"result": "success"}}' \
    '{"check": true, "snapshot": true}'
  [ "$status" -eq 0 ]
  [[ "$output" == *"The optional check did not pass"* ]]
  gate '{"plan": {"result": "success"}, "check": {"result": "success"}, "optional-check": {"result": "skipped"}}' \
    '{"check": true}'
  [ "$status" -eq 0 ]
  [[ "$output" != *"optional check"* ]]
}

# stage_context <snapshot planned> <dependencies result> <pushed>
stage_context() {
  jq --null-input --compact-output --argjson snapshot "$1" --arg dependencies "$2" --arg pushed "$3" '
    {results: {plan: "success", dependencies: $dependencies},
     outputs: {plan: {stages: ({snapshot: $snapshot} | tojson)},
               dependencies: (if $pushed == "" then {} else {pushed: $pushed} end)}}'
}

@test "the snapshot is built beside the check, before the check has a result" {
  [ "$(runs snapshot-stage "$(stage_context true skipped '')")" = "true" ]
  [ "$(yq '.jobs."snapshot-stage".needs | contains(["check"])' "$workflow")" = "false" ]
  [ "$(yq '.jobs."snapshot-stage".secrets | keys | join(",")' "$workflow")" = "GRADLE_ENCRYPTION_KEY" ]
}

@test "no snapshot is built when the plan holds none or the dependencies pushed a commit" {
  [ "$(runs snapshot-stage "$(stage_context false skipped '')")" = "false" ]
  [ "$(runs snapshot-stage "$(stage_context true success true)")" = "false" ]
  [ "$(runs snapshot-stage "$(stage_context true failure '')")" = "false" ]
}

@test "a snapshot whose build failed is not uploaded" {
  KW_STAGE_RESULT=failure
  export KW_STAGE_RESULT
  [ "$(runs snapshot "$(context success skipped '' skipped skipped false snapshot)")" = "false" ]
}

@test "the key of the configuration cache reaches a build only on a push, and no other secret reaches the check" {
  local line found=0
  while IFS= read -r line; do
    found=$((found + 1))
    [[ "$line" == *"startsWith(fromJSON("*").run.event, 'push-') && secrets.GRADLE_ENCRYPTION_KEY || ''"* ]]
  done < <(grep -h 'secrets.GRADLE_ENCRYPTION_KEY' "$repository_root"/.github/workflows/*.yml)
  [ "$found" -eq 5 ]
  [ "$(yq '.jobs.check.secrets | keys | join(",")' "$workflow")" = "GRADLE_ENCRYPTION_KEY" ]
  [ "$(yq '.on.workflow_call.secrets | keys | join(",")' "$repository_root/.github/workflows/check.yml")" = "GRADLE_ENCRYPTION_KEY" ]
}

