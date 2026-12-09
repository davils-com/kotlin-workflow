#!/usr/bin/env bats

load helpers

publishing='${{ fromJSON(inputs.plan || needs.plan.outputs.config).publish.runs-on }}'
global='${{ fromJSON(inputs.plan || needs.plan.outputs.config).runs-on }}'
release="$repository_root/.github/workflows/release.yml"
snapshot="$repository_root/.github/workflows/snapshot.yml"

@test "a release builds and uploads on the runner of the publishing jobs" {
  [ "$(yq '.jobs.preflight.runs-on' "$release")" = "$publishing" ]
  [ "$(yq '.jobs.publish.runs-on' "$release")" = "$publishing" ]
}

@test "a snapshot builds on the runner of the publishing jobs and uploads on the global one" {
  [ "$(yq '.jobs.stage.runs-on' "$snapshot")" = "$publishing" ]
  [ "$(yq '.jobs.publish.runs-on' "$snapshot")" = "$global" ]
}

@test "the smoke test and the GitHub release stay on the global runner" {
  [ "$(yq '.jobs.smoke.runs-on' "$release")" = "$global" ]
  [ "$(yq '.jobs.github-release.runs-on' "$release")" = "$global" ]
}
