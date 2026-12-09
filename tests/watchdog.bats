#!/usr/bin/env bats

load helpers

setup() {
  setup_workspace
  fake_gh
  export KW_REPOSITORY=davils-com/library KW_RUN_ID=7 KW_RUN_ATTEMPT=1 KW_QUEUE_MINUTES=30 KW_BUDGET_MINUTES=5 KW_POLL_SECONDS=0
  export KW_MATRIX='[{"name":"ubuntu-latest","runs-on":"ubuntu-latest","primary":true},{"name":"macos-latest","runs-on":"macos-latest","primary":false}]'
  jobs=repos/davils-com/library/actions/runs/7/attempts/1/jobs
  cancel=repos/davils-com/library/actions/runs/7/cancel
}

teardown() {
  teardown_workspace
}

watch() {
  run "$repository_root/actions/check-watchdog/watch.sh"
}

# job <name> <status> <created_at>
job() {
  printf '{"name":"%s","status":"%s","created_at":"%s"}' "$1" "$2" "$3"
}

recent() {
  date -u +%Y-%m-%dT%H:%M:%SZ
}

@test "the watch ends as soon as every leg has a runner" {
  gh_answer "$jobs" <<<"{\"jobs\":[$(job 'Pipeline / Check / Check (ubuntu-latest)' in_progress "$(recent)"),$(job 'Pipeline / Check / Check (macos-latest)' completed "$(recent)")]}"
  watch
  [ "$status" -eq 0 ]
  [[ "$output" == *"Every leg of the check has a runner."* ]]
  ! grep -q 'cancel' "$workspace/gh-calls"
}

@test "a leg that waits past the limit cancels the run and names its runner" {
  gh_answer "$jobs" <<<"{\"jobs\":[$(job 'Pipeline / Check / Check (ubuntu-latest)' in_progress "$(recent)"),$(job 'Pipeline / Check / Check (macos-latest)' queued 2026-01-01T00:00:00Z)]}"
  echo '{}' | gh_answer "$cancel"
  watch
  [ "$status" -eq 1 ]
  [[ "$output" == *"::error::The check leg macos-latest waited"*"longer than timeout.queue (30 minutes)"* ]]
  grep -q "api --method POST $cancel" "$workspace/gh-calls"
}

@test "a leg that waits within the limit is watched until it runs" {
  gh_answer "$jobs" 1 <<<"{\"jobs\":[$(job 'Check (ubuntu-latest)' in_progress "$(recent)"),$(job 'Check (macos-latest)' queued "$(recent)")]}"
  gh_answer "$jobs" 2 <<<"{\"jobs\":[$(job 'Check (ubuntu-latest)' in_progress "$(recent)"),$(job 'Check (macos-latest)' in_progress "$(recent)")]}"
  watch
  [ "$status" -eq 0 ]
  [ "$(grep -c 'attempts/1/jobs' "$workspace/gh-calls")" = "2" ]
  ! grep -q 'cancel' "$workspace/gh-calls"
}

@test "a leg whose job does not exist yet is not counted as waiting" {
  gh_answer "$jobs" 1 <<<'{"jobs":[]}'
  gh_answer "$jobs" 2 <<<"{\"jobs\":[$(job 'Check (ubuntu-latest)' in_progress 2026-01-01T00:00:00Z),$(job 'Check (macos-latest)' in_progress 2026-01-01T00:00:00Z)]}"
  watch
  [ "$status" -eq 0 ]
  ! grep -q 'cancel' "$workspace/gh-calls"
}

@test "a run that cannot be cancelled only warns" {
  gh_answer "$jobs" <<<"{\"jobs\":[$(job 'Check (ubuntu-latest)' in_progress "$(recent)"),$(job 'Check (macos-latest)' queued 2026-01-01T00:00:00Z)]}"
  watch
  [ "$status" -eq 0 ]
  [[ "$output" == *"::error::The check leg macos-latest waited"* ]]
  [[ "$output" == *"::warning::The run could not be cancelled"* ]]
}

@test "jobs that cannot be read leave the run alone" {
  watch
  [ "$status" -eq 0 ]
  [[ "$output" == *"::warning::The jobs of this run could not be read"* ]]
}

@test "the watch stops at its budget" {
  export KW_BUDGET_MINUTES=0
  gh_answer "$jobs" <<<'{"jobs":[]}'
  watch
  [ "$status" -eq 0 ]
  [[ "$output" == *"Stopped watching the check after 0 minutes."* ]]
}

@test "the pipeline watches the queue of the check only when the check runs and the limit is set" {
  workflow="$repository_root/.github/workflows/pipeline.yml"
  [ "$(yq '.jobs.watchdog.needs | join(",")' "$workflow")" = "$(yq '.jobs.check.needs | join(",")' "$workflow")" ]
  [[ "$(yq '.jobs.watchdog.if' "$workflow")" == *"timeout.queue > 0"* ]]
  [ "$(yq '.jobs.watchdog.permissions.actions' "$workflow")" = "write" ]
  [ "$(yq '.jobs.watchdog["runs-on"]' "$workflow")" = "ubuntu-latest" ]
}

@test "a leg runs with the timeout of its runner" {
  [ "$(yq '.jobs.check["timeout-minutes"]' "$repository_root/.github/workflows/check.yml")" = '${{ matrix.timeout || fromJSON(inputs.plan || needs.plan.outputs.config).timeout.check }}' ]
}
