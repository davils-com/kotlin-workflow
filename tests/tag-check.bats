#!/usr/bin/env bats

# The tag tasks: run through the init script, with the arguments of the project, without the
# configuration cache, and reported by what Gradle says it ran.

load helpers

setup() {
  setup_workspace
  fake_gradlew
  export KW_CONFIG
  KW_CONFIG="$(default_config | jq --compact-output '.["working-directory"] = "."')"
}

teardown() {
  teardown_workspace
}

@test "the tag tasks run through the init script and are reported" {
  FAKE_GRADLE_OUTPUT=$'> Task :kreateChangelogCheck\nKW-TAG|:kreateChangelogCheck\nKW-TAG|:api:kreateApiSemverCheck' \
    run "$repository_root/actions/tag-check/run.sh"
  [ "$status" -eq 0 ]
  invocation="$(cat "$workspace/gradle-invocations")"
  [[ "$invocation" == "kotlinWorkflowTagCheck --init-script $repository_root/actions/tag-check/tag-tasks.init.gradle.kts -PkotlinWorkflow.tagTasks=kreateChangelogCheck,kreateApiSemverCheck --stacktrace --no-configuration-cache" ]]
  [ "$(output_value tasks)" = '[":kreateChangelogCheck",":api:kreateApiSemverCheck"]' ]
  grep -q 'Ran with the version of the tag' "$GITHUB_STEP_SUMMARY"
}

@test "a build without any tag task says so" {
  run "$repository_root/actions/tag-check/run.sh"
  [ "$status" -eq 0 ]
  [ "$(output_value tasks)" = '[]' ]
  grep -q 'would have run none of them either' "$GITHUB_STEP_SUMMARY"
}

@test "a failing tag task fails the job" {
  cat >"$workspace/gradlew" <<'SCRIPT'
#!/usr/bin/env bash
echo "> Task :kreateChangelogCheck FAILED"
exit 1
SCRIPT
  run "$repository_root/actions/tag-check/run.sh"
  [ "$status" -ne 0 ]
}

@test "the token reaches the build as GITHUB_TOKEN only" {
  KW_GITHUB_TOKEN=secret run "$repository_root/actions/tag-check/run.sh"
  [ "$status" -eq 0 ]
  grep -q '^GITHUB_TOKEN=secret$' "$workspace/gradle-environment"
  ! grep -q '^KW_GITHUB_TOKEN=' "$workspace/gradle-environment"
}

@test "the configuration cache stays off whatever the project's arguments say" {
  KW_CONFIG="$(jq --compact-output '.gradle.args = ["--configuration-cache"]' <<<"$KW_CONFIG")" \
    run "$repository_root/actions/tag-check/run.sh"
  [ "$status" -eq 0 ]
  [[ "$(cat "$workspace/gradle-invocations")" == *"--configuration-cache --no-configuration-cache" ]]
}

@test "a missing tag task fails only when the project asks for every one" {
  FAKE_GRADLE_OUTPUT='KW-TAG|:kreateChangelogCheck' run "$repository_root/actions/tag-check/run.sh"
  [ "$status" -eq 0 ]
  KW_CONFIG="$(jq --compact-output '.check.reuse["require-tag-tasks"] = true' <<<"$KW_CONFIG")" \
    FAKE_GRADLE_OUTPUT='KW-TAG|:kreateChangelogCheck' run "$repository_root/actions/tag-check/run.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"no task kreateApiSemverCheck"* ]]
  KW_CONFIG="$(jq --compact-output '.check.reuse["require-tag-tasks"] = true' <<<"$KW_CONFIG")" \
    FAKE_GRADLE_OUTPUT=$'KW-TAG|:kreateChangelogCheck\nKW-TAG|:api:kreateApiSemverCheck' \
    run "$repository_root/actions/tag-check/run.sh"
  [ "$status" -eq 0 ]
}
