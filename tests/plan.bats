#!/usr/bin/env bats

load helpers

setup() {
  setup_workspace
  unset KW_CONFIG KW_STAGES KW_DRY_RUN KW_CHANGED_FILES KW_CRON KW_PR_DRAFT
  export KW_SHA=0123456789abcdef0123456789abcdef01234567 KW_REPOSITORY=davils-com/library
  export KW_WORKFLOW_REPOSITORY=davils-com/kotlin-workflow KW_WORKFLOW_SHA=89abcdef0123456789abcdef0123456789abcdef
  export KW_CONFIG_FILE="$workspace/kotlin-workflow.yml"
}

teardown() {
  teardown_workspace
}

plan() {
  run "$repository_root/actions/plan/plan.sh"
}

pull_request() {
  export KW_EVENT_NAME=pull_request KW_REF=refs/pull/7/merge KW_REF_NAME=7/merge
}

push_to() {
  export KW_EVENT_NAME=push KW_REF="refs/heads/$1" KW_REF_NAME="$1"
}

tag() {
  export KW_EVENT_NAME=push KW_REF="refs/tags/$1" KW_REF_NAME="$1"
}

stage() {
  output_value stages | jq --raw-output ".\"$1\""
}

config() {
  output_value config | jq --raw-output "$1"
}

@test "a pull request checks on Ubuntu and reviews dependencies only" {
  pull_request
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value event)" = "pull-request" ]
  [ "$(stage check)" = "true" ]
  [ "$(stage security)" = "true" ]
  [ "$(stage snapshot)" = "false" ]
  [ "$(output_value matrix | jq 'length')" = "1" ]
  [ "$(config '.security.gradle.enabled')" = "false" ]
  [ "$(config '.security["dependency-review"].enabled')" = "true" ]
  [ "$(config '.run["cache-mode"]')" = "read-only" ]
}

@test "a push to develop publishes a snapshot and writes the cache" {
  push_to develop
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value event)" = "push-develop" ]
  [ "$(stage snapshot)" = "true" ]
  [ "$(stage release)" = "false" ]
  [ "$(config '.run["cache-mode"]')" = "read-write" ]
}

@test "a push to a feature branch checks and never writes the cache" {
  push_to feature/login
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value event)" = "push-other" ]
  [ "$(stage check)" = "true" ]
  [ "$(stage snapshot)" = "false" ]
  [ "$(config '.run["cache-mode"]')" = "read-only" ]
}

@test "a tag releases and hands the version to the build" {
  tag 4.2.0
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value event)" = "tag" ]
  [ "$(output_value version)" = "4.2.0" ]
  [ "$(stage release)" = "true" ]
  [ "$(config '.env.CI_COMMIT_TAG')" = "4.2.0" ]
}

@test "a tag with a v is accepted and the build sees the plain version" {
  tag v1.5.0
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value version)" = "1.5.0" ]
  [ "$(config '.env.CI_COMMIT_TAG')" = "1.5.0" ]
}

@test "a tag prefix is removed from the version" {
  tag library-2.0.0
  export KW_CONFIG='release: { tag: { prefix: "library-" } }'
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value version)" = "2.0.0" ]
}

@test "the project file overrides the defaults" {
  pull_request
  cat >"$KW_CONFIG_FILE" <<'YAML'
jdk:
  version: "21"
check:
  tasks: [verify]
YAML
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.jdk.version')" = "21" ]
  [ "$(config '.check.tasks | join(",")')" = "verify" ]
  [ "$(config '.jdk.distribution')" = "temurin" ]
}

@test "the config input wins over the project file" {
  pull_request
  echo 'jdk: { version: "21" }' >"$KW_CONFIG_FILE"
  export KW_CONFIG='jdk: { version: "17" }'
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.jdk.version')" = "17" ]
}

@test "a number is accepted where a string is expected" {
  pull_request
  export KW_CONFIG='jdk: { version: 21 }'
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.jdk.version')" = "21" ]
  [ "$(config '.jdk.version | type')" = "string" ]
}

@test "an unknown option stops the plan and names its path" {
  pull_request
  export KW_CONFIG='check: { taskz: [check] }'
  plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"check.taskz: unknown option"* ]]
}

@test "a value of the wrong type stops the plan" {
  pull_request
  export KW_CONFIG='check: { tasks: check }'
  plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"check.tasks: expected array, got string"* ]]
}

@test "every problem of a configuration is reported at once" {
  pull_request
  export KW_CONFIG='{ check: { taskz: [] }, jdk: { version: [] } }'
  plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"check.taskz"* ]]
  [[ "$output" == *"jdk.version"* ]]
}

@test "environment variables are free-form" {
  pull_request
  export KW_CONFIG='env: { KREATE_REQUIRE_CMAKE: "true" }'
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.env.KREATE_REQUIRE_CMAKE')" = "true" ]
}

@test "the policy of an event widens the operating system matrix" {
  push_to develop
  export KW_CONFIG='policy: { push-develop: { os: [ubuntu-latest, macos-latest, windows-latest] } }'
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value matrix | jq 'length')" = "3" ]
  [ "$(output_value matrix | jq --raw-output '.[0].primary')" = "true" ]
  [ "$(output_value matrix | jq --raw-output '.[2].primary')" = "false" ]
  [ "$(output_value matrix | jq --raw-output '.[1]["runs-on"]')" = "macos-latest" ]
}

@test "the overrides of an event change any option for that event only" {
  export KW_CONFIG='policy: { push-main: { overrides: { check: { reproducible: { enabled: true } } } } }'
  push_to main
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.check.reproducible.enabled')" = "true" ]
  : >"$GITHUB_OUTPUT"
  pull_request
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.check.reproducible.enabled')" = "false" ]
}

@test "overrides are validated like the rest and cannot change the policy" {
  pull_request
  export KW_CONFIG='policy: { pull-request: { overrides: { check: { nope: 1 }, policy: {} } } }'
  plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"policy.pull-request.overrides.check.nope: unknown option"* ]]
  [[ "$output" == *"overrides cannot change the policy"* ]]
}

@test "a change of documentation alone skips every stage" {
  pull_request
  printf 'README.md\ndocs/guide/setup.md\n' >"$workspace/changed"
  export KW_CHANGED_FILES="$workspace/changed"
  plan
  [ "$status" -eq 0 ]
  [ "$(stage check)" = "false" ]
  [ "$(stage security)" = "false" ]
  grep -q "only ignored paths changed" "$GITHUB_STEP_SUMMARY"
}

@test "a change of documentation on main runs nothing" {
  push_to main
  printf 'README.md\n' >"$workspace/changed"
  export KW_CHANGED_FILES="$workspace/changed"
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value stages | jq '[.[] | select(.)] | length')" = "0" ]
}

@test "the docs stage is gone" {
  export KW_EVENT_NAME=workflow_dispatch KW_REF=refs/heads/develop KW_REF_NAME=develop
  export KW_STAGES='check, docs'
  plan
  [ "$status" -ne 0 ]
  [[ "$output" == *"unknown stage: docs"* ]]
  : >"$GITHUB_OUTPUT"
  unset KW_STAGES
  echo 'docs: { engine: dokka }' >"$KW_CONFIG_FILE"
  plan
  [ "$status" -ne 0 ]
}

@test "one changed source file keeps every stage" {
  pull_request
  printf 'README.md\nsrc/main/kotlin/App.kt\n' >"$workspace/changed"
  export KW_CHANGED_FILES="$workspace/changed"
  plan
  [ "$status" -eq 0 ]
  [ "$(stage check)" = "true" ]
}

@test "a tag is never skipped for its paths" {
  tag 1.0.0
  printf 'README.md\n' >"$workspace/changed"
  export KW_CHANGED_FILES="$workspace/changed"
  plan
  [ "$status" -eq 0 ]
  [ "$(stage release)" = "true" ]
}

@test "a draft runs unless the project switches drafts off" {
  pull_request
  export KW_PR_DRAFT=true
  plan
  [ "$(stage check)" = "true" ]
  : >"$GITHUB_OUTPUT"
  export KW_CONFIG='pull-request: { drafts: false }'
  plan
  [ "$status" -eq 0 ]
  [ "$(stage check)" = "false" ]
}

@test "a schedule starts the stages its cron is mapped to" {
  export KW_EVENT_NAME=schedule KW_REF=refs/heads/main KW_REF_NAME=main KW_CRON='0 4 * * 0'
  export KW_CONFIG='schedule: { crons: { "0 4 * * 0": [benchmark] } }'
  plan
  [ "$status" -eq 0 ]
  [ "$(stage benchmark)" = "true" ]
  [ "$(stage security)" = "false" ]
}

@test "a schedule without a mapping runs the full security stage" {
  export KW_EVENT_NAME=schedule KW_REF=refs/heads/main KW_REF_NAME=main KW_CRON='0 4 * * 1'
  plan
  [ "$status" -eq 0 ]
  [ "$(stage security)" = "true" ]
  [ "$(config '.security.gradle.enabled')" = "true" ]
}

@test "the stages input replaces the policy and is validated" {
  export KW_EVENT_NAME=workflow_dispatch KW_REF=refs/heads/develop KW_REF_NAME=develop
  export KW_STAGES='check, release, benchmark'
  plan
  [ "$status" -eq 0 ]
  [ "$(stage release)" = "true" ]
  [ "$(stage benchmark)" = "true" ]
  [ "$(stage check)" = "true" ]
  [ "$(stage security)" = "false" ]
  : >"$GITHUB_OUTPUT"
  export KW_STAGES='deploy'
  plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown stage: deploy"* ]]
}

@test "a dry run reaches the release configuration" {
  export KW_EVENT_NAME=workflow_dispatch KW_REF=refs/heads/develop KW_REF_NAME=develop KW_DRY_RUN=true
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.release["dry-run"]')" = "true" ]
}

@test "a custom develop branch is recognised" {
  push_to next
  export KW_CONFIG='branches: { develop: next }'
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value event)" = "push-develop" ]
}

@test "another configuration version is refused" {
  pull_request
  export KW_CONFIG='version: 2'
  plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"only version 1 is supported"* ]]
}

@test "a pull request offers the dependencies stage and knows whether the catalog changed" {
  pull_request
  printf 'gradle/libs.versions.toml\n' >"$workspace/changed"
  export KW_CHANGED_FILES="$workspace/changed"
  plan
  [ "$status" -eq 0 ]
  [ "$(stage dependencies)" = "true" ]
  [ "$(config '.run["catalog-changed"]')" = "true" ]
}

@test "a pull request that leaves the catalog alone does not ask for a repair" {
  pull_request
  printf 'src/main/kotlin/App.kt\n' >"$workspace/changed"
  export KW_CHANGED_FILES="$workspace/changed"
  plan
  [ "$(config '.run["catalog-changed"]')" = "false" ]
}

@test "a change of the Gradle wrapper asks for a repair too" {
  pull_request
  printf 'gradle/wrapper/gradle-wrapper.properties\n' >"$workspace/changed"
  export KW_CHANGED_FILES="$workspace/changed"
  plan
  [ "$(config '.run["catalog-changed"]')" = "true" ]
}

@test "an unknown list of changes is treated as a change of the catalog" {
  pull_request
  plan
  [ "$(config '.run["catalog-changed"]')" = "true" ]
}

@test "a project names its own catalog" {
  pull_request
  printf 'build/versions.toml\n' >"$workspace/changed"
  export KW_CHANGED_FILES="$workspace/changed"
  export KW_CONFIG='dependencies: { catalog: build/versions.toml }'
  plan
  [ "$(config '.run["catalog-changed"]')" = "true" ]
}

@test "publishing without the check stage is refused" {
  export KW_EVENT_NAME=workflow_dispatch KW_REF=refs/heads/develop KW_REF_NAME=develop
  export KW_STAGES='release, benchmark'
  plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"release publishes only what a check verified"* ]]
  : >"$GITHUB_OUTPUT"
  push_to develop
  echo 'policy: { push-develop: { stages: [snapshot] } }' >"$KW_CONFIG_FILE"
  export KW_STAGES=''
  plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"snapshot publishes only what a check verified"* ]]
}

@test "the fingerprint is a SHA-256 of the check and stays the same from develop to the tag" {
  push_to develop
  plan
  [ "$status" -eq 0 ]
  develop="$(output_value fingerprint)"
  [[ "$develop" =~ ^[0-9a-f]{64}$ ]]
  : >"$GITHUB_OUTPUT"
  push_to main
  plan
  [ "$(output_value fingerprint)" = "$develop" ]
  : >"$GITHUB_OUTPUT"
  tag 4.2.0
  plan
  [ "$(config '.env.CI_COMMIT_TAG')" = "4.2.0" ]
  [ "$(output_value fingerprint)" = "$develop" ]
}

@test "the fingerprint changes with the commit, the workflow and everything the check reads" {
  push_to develop
  plan
  base="$(output_value fingerprint)"
  local change
  for change in KW_SHA=1123456789abcdef0123456789abcdef01234567 KW_WORKFLOW_SHA=99abcdef0123456789abcdef0123456789abcdef \
                KW_REPOSITORY=davils-com/other KW_WORKFLOW_REPOSITORY=someone/kotlin-workflow; do
    : >"$GITHUB_OUTPUT"
    env "$change" "$repository_root/actions/plan/plan.sh" >/dev/null
    [ -n "$(output_value fingerprint)" ]
    [ "$(output_value fingerprint)" != "$base" ]
  done
  local option
  for option in 'check: { tasks: [check, koverVerify] }' 'env: { FLAVOUR: strict }' 'jdk: { version: "21" }' \
                'gradle: { args: [--info] }' 'tools: { cmake: true }' 'working-directory: library' \
                'gradle: { validate-wrappers: false }' 'gradle: { configuration-cache: false }' \
                'check: { reproducible: { tasks: [assemble] } }' 'check: { primary-tasks: [koverXmlReport] }'; do
    : >"$GITHUB_OUTPUT"
    echo "$option" >"$KW_CONFIG_FILE"
    plan
    [ "$status" -eq 0 ]
    [ "$(output_value fingerprint)" != "$base" ]
  done
}

@test "the fingerprint leaves out what a verdict covers on its own and what does not change the check" {
  push_to develop
  plan
  base="$(output_value fingerprint)"
  local option
  for option in 'policy: { push-develop: { os: [ubuntu-latest, windows-latest] } }' \
                'check: { reproducible: { enabled: true } }' 'check: { reuse: { wait-minutes: 5 } }' \
                'gradle: { cache-write-branches: [develop] }' 'timeout: { check: 90 }' 'release: { sign: false }' \
                'security: { sbom: { enabled: false } }'; do
    : >"$GITHUB_OUTPUT"
    echo "$option" >"$KW_CONFIG_FILE"
    plan
    [ "$status" -eq 0 ]
    [ "$(output_value fingerprint)" = "$base" ]
  done
}

@test "a project that checks more on develop than on a tag still gets the same fingerprint" {
  cat >"$KW_CONFIG_FILE" <<'YAML'
policy:
  push-develop:
    os: [ubuntu-latest, windows-latest]
    overrides: { check: { reproducible: { enabled: true } } }
  tag:
    os: [ubuntu-latest]
YAML
  push_to develop
  plan
  develop="$(output_value fingerprint)"
  [ "$(output_value requirement | jq --compact-output '[.legs[]["runs-on"]]')" = '["ubuntu-latest","windows-latest"]' ]
  [ "$(output_value requirement | jq '.reproducible')" = "true" ]
  : >"$GITHUB_OUTPUT"
  tag 4.2.0
  plan
  [ "$(output_value fingerprint)" = "$develop" ]
  [ "$(output_value requirement | jq --compact-output '.legs')" = '[{"name":"ubuntu-latest","runs-on":"ubuntu-latest","primary":true}]' ]
  [ "$(output_value requirement | jq '.reproducible')" = "false" ]
}

@test "a different check of one event changes its fingerprint" {
  push_to develop
  plan
  develop="$(output_value fingerprint)"
  : >"$GITHUB_OUTPUT"
  echo 'policy: { tag: { overrides: { check: { tasks: [assemble] } } } }' >"$KW_CONFIG_FILE"
  tag 4.2.0
  plan
  [ "$(output_value fingerprint)" != "$develop" ]
}

@test "only a push to main and a tag look for a verdict" {
  local event
  push_to main
  plan
  [ "$(output_value reuse)" = "true" ]
  [ "$(output_value tag-check)" = "false" ]
  : >"$GITHUB_OUTPUT"
  tag 4.2.0
  plan
  [ "$(output_value reuse)" = "true" ]
  [ "$(output_value tag-check)" = "true" ]
  for event in develop feature/x; do
    : >"$GITHUB_OUTPUT"
    push_to "$event"
    plan
    [ "$(output_value reuse)" = "false" ]
    [ "$(output_value tag-check)" = "false" ]
  done
  : >"$GITHUB_OUTPUT"
  pull_request
  plan
  [ "$(output_value reuse)" = "false" ]
}

@test "reuse can be switched off, for every event or for one" {
  echo 'check: { reuse: { enabled: false } }' >"$KW_CONFIG_FILE"
  tag 4.2.0
  plan
  [ "$(output_value reuse)" = "false" ]
  [ "$(output_value tag-check)" = "true" ]
  : >"$GITHUB_OUTPUT"
  echo 'policy: { push-main: { overrides: { check: { reuse: { enabled: false } } } } }' >"$KW_CONFIG_FILE"
  push_to main
  plan
  [ "$(output_value reuse)" = "false" ]
}

@test "without the identity of the workflow there is no fingerprint and no reuse" {
  unset KW_WORKFLOW_SHA
  tag 4.2.0
  plan
  [ "$status" -eq 0 ]
  [ -z "$(output_value fingerprint)" ]
  [ "$(output_value reuse)" = "false" ]
}

@test "a push to main without the check stage looks for no verdict" {
  echo 'policy: { push-main: { stages: [benchmark] } }' >"$KW_CONFIG_FILE"
  push_to main
  plan
  [ "$(output_value reuse)" = "false" ]
}

@test "the wait for an earlier check is bounded and its job outlives it" {
  tag 4.2.0
  plan
  [ "$(config '.check.reuse["wait-minutes"]')" = "30" ]
  [ "$(config '.run["reuse-timeout"]')" = "40" ]
  local wait
  for wait in -1 301 1.5 '"ten"'; do
    : >"$GITHUB_OUTPUT"
    echo "check: { reuse: { wait-minutes: $wait } }" >"$KW_CONFIG_FILE"
    plan
    [ "$status" -eq 1 ]
  done
}

@test "the tag tasks default to the tasks of Kreate that read the tag" {
  tag 4.2.0
  plan
  [ "$(config '.check.reuse["tag-tasks"] | join(",")')" = "kreateChangelogCheck,kreateApiSemverCheck" ]
}

@test "a release that could not name its check is refused when the pipeline asks for it" {
  unset KW_WORKFLOW_SHA
  export KW_IDENTITY_REQUIRED=true
  tag 4.2.0
  plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot name its kotlin-workflow"* ]]
  : >"$GITHUB_OUTPUT"
  push_to develop
  plan
  [ "$status" -eq 0 ]
  : >"$GITHUB_OUTPUT"
  export KW_IDENTITY_REQUIRED=false
  tag 4.2.0
  plan
  [ "$status" -eq 0 ]
}

@test "a configuration that switches dependency verification off, to lenient or to writing is refused" {
  push_to develop
  local setting
  for setting in \
    'gradle: { args: ["--dependency-verification=off"] }' \
    'gradle: { args: ["--dependency-verification", "lenient"] }' \
    'gradle: { args: ["-F", "off"] }' \
    'gradle: { args: ["-Foff"] }' \
    'gradle: { args: ["--write-verification-metadata", "sha256"] }' \
    'gradle: { args: ["-M", "sha256"] }' \
    'gradle: { args: ["-Dorg.gradle.dependency.verification=off"] }' \
    'env: { GRADLE_OPTS: "-Dorg.gradle.dependency.verification=lenient" }' \
    'env: { ORG_GRADLE_DEPENDENCY_VERIFICATION: "off" }' \
    'check: { invocations: [["integrationTest", "--dependency-verification=off"]] }' \
    'policy: { push-develop: { overrides: { gradle: { args: ["--dependency-verification=lenient"] } } } }' \
    'gradle: { args: ["-F"] }' \
    'gradle: { args: ["--dependency-verification"] }' \
    'gradle: { args: ["--system-prop=org.gradle.dependency.verification=lenient"] }' \
    'gradle: { args: ["--system-prop", "org.gradle.dependency.verification=off"] }' \
    'gradle: { args: ["-g", "/tmp/elsewhere"] }' \
    'gradle: { args: ["-g/tmp/elsewhere"] }' \
    'gradle: { args: ["--gradle-user-home=/tmp/elsewhere"] }' \
    'env: { GRADLE_USER_HOME: "/tmp/elsewhere" }' \
    'env: { GRADLE_OPTS: "@/tmp/options" }' \
    'env: { JAVA_TOOL_OPTIONS: "-Xmx1g @options.txt" }' \
    'env: { JDK_JAVA_OPTIONS: "@options.txt" }' \
    'env: { GRADLE_OPTS: "-Dorg.gradle.dependency.verification=strict -Dorg.gradle.dependency.verification=off" }' \
    'env: { SETTINGS: { "org.gradle.dependency.verification": "off" } }' \
    'env: { SETTINGS: ["-Dorg.gradle.dependency.verification=lenient"] }' \
    'policy: { push-develop: { overrides: { env: { GRADLE_OPTS: "-Dorg.gradle.dependency.verification=off" } } } }' \
    'policy: { push-develop: { overrides: { env: { GRADLE_USER_HOME: "/tmp/elsewhere" } } } }'; do
    : >"$GITHUB_OUTPUT"
    echo "$setting" >"$KW_CONFIG_FILE"
    plan
    if [ "$status" -ne 1 ] || [[ "$output" != *"::error::"*@(verification|user home|argument file)* ]]; then
      echo "not refused: $setting"
      echo "$output"
      return 1
    fi
  done
}

@test "the strict forms of dependency verification pass" {
  push_to develop
  local setting
  for setting in \
    'gradle: { args: ["--stacktrace", "--dependency-verification=strict", "-Dorg.gradle.dependency.verification=strict"] }' \
    'gradle: { args: ["-F", "strict", "-Fstrict", "--dependency-verification", "strict"] }' \
    'gradle: { args: ["--system-prop=org.gradle.dependency.verification=strict", "--system-prop", "org.gradle.dependency.verification=strict"] }' \
    'check: { invocations: [["test", "-F", "strict"]] }' \
    'env: { CFLAGS: "-MD -F/opt/frameworks", GRADLE_OPTS: "-Xmx2g -Dorg.gradle.dependency.verification=strict", NOTE: "mail@example.com" }'; do
    : >"$GITHUB_OUTPUT"
    echo "$setting" >"$KW_CONFIG_FILE"
    plan
    if [ "$status" -ne 0 ]; then
      echo "refused: $setting"
      echo "$output"
      return 1
    fi
  done
}

@test "the publishing jobs run on the global runner unless a project names one" {
  push_to develop
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.publish["runs-on"]')" = "ubuntu-latest" ]
}

@test "the publishing jobs follow a changed global runner" {
  push_to develop
  export KW_CONFIG='runs-on: self-hosted'
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.publish["runs-on"]')" = "self-hosted" ]
}

@test "a project moves the publishing jobs to their own runner" {
  push_to develop
  export KW_CONFIG='publish: { runs-on: macos-latest }'
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.publish["runs-on"]')" = "macos-latest" ]
  [ "$(config '.["runs-on"]')" = "ubuntu-latest" ]
}

@test "an override moves the publishing jobs of one event only" {
  cat >"$KW_CONFIG_FILE" <<'YAML'
policy:
  tag:
    overrides:
      publish: { runs-on: macos-latest }
YAML
  tag 4.2.0
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.publish["runs-on"]')" = "macos-latest" ]
  : >"$GITHUB_OUTPUT"
  push_to develop
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.publish["runs-on"]')" = "ubuntu-latest" ]
}

@test "the runner of the publishing jobs is a label, not a list" {
  push_to develop
  export KW_CONFIG='publish: { runs-on: [self-hosted, macOS] }'
  plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"publish.runs-on: expected string, got array"* ]]
}

@test "the runner of the publishing jobs leaves the fingerprint alone" {
  push_to develop
  plan
  [ "$status" -eq 0 ]
  base="$(output_value fingerprint)"
  : >"$GITHUB_OUTPUT"
  echo 'publish: { runs-on: macos-latest }' >"$KW_CONFIG_FILE"
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value fingerprint)" = "$base" ]
}

@test "a leg takes the timeout of its runner, or the timeout of the check" {
  push_to develop
  export KW_CONFIG='policy: { push-develop: { os: [ubuntu-latest, macos-latest, { name: arm, runs-on: [self-hosted, arm64] }] } }'
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value matrix | jq --raw-output '.[0].timeout')" = "45" ]
  [ "$(output_value matrix | jq --raw-output '.[1].timeout')" = "60" ]
  [ "$(output_value matrix | jq --raw-output '.[2].timeout')" = "45" ]
}

@test "a project sets the timeout of further runners and keeps the default of macOS" {
  push_to develop
  export KW_CONFIG='timeout: { check: 30, check-os: { windows-latest: 50 } }
policy: { push-develop: { os: [ubuntu-latest, windows-latest, macos-latest] } }'
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value matrix | jq --compact-output '[.[].timeout]')" = "[30,50,60]" ]
}

@test "the timeout of a leg leaves the fingerprint and the requirement alone" {
  push_to develop
  plan
  [ "$status" -eq 0 ]
  base="$(output_value fingerprint)"
  requirement="$(output_value requirement)"
  : >"$GITHUB_OUTPUT"
  echo 'timeout: { check-os: { ubuntu-latest: 90 } }' >"$KW_CONFIG_FILE"
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value fingerprint)" = "$base" ]
  [ "$(output_value requirement)" = "$requirement" ]
  [[ "$requirement" != *timeout* ]]
}

@test "the new options are validated" {
  push_to develop
  export KW_CONFIG='timeout: { queue: -1, check-os: { macos-latest: 0, windows-latest: two } }
release: { upload: { mode: fast, retries: 1.5, backoff-seconds: 301 } }
publish: { retries: 11 }'
  plan
  [ "$status" -eq 1 ]
  [[ "$output" == *"timeout.check-os.macos-latest: expected a whole number of minutes from 1 to 360, got 0"* ]]
  [[ "$output" == *"timeout.check-os.windows-latest: expected a whole number"* ]]
  [[ "$output" == *"timeout.queue: expected a whole number of minutes from 0 to 360, got -1"* ]]
  [[ "$output" == *"release.upload.mode: 'fast' is not one of staged, gradle"* ]]
  [[ "$output" == *"release.upload.retries: expected a whole number from 0 to 20, got 1.5"* ]]
  [[ "$output" == *"release.upload.backoff-seconds: expected a whole number from 0 to 300, got 301"* ]]
  [[ "$output" == *"publish.retries: expected a whole number from 0 to 10, got 11"* ]]
}

@test "a release uploads staged unless the project asks for Gradle" {
  tag 1.0.0
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.release.upload.mode')" = "staged" ]
  : >"$GITHUB_OUTPUT"
  export KW_CONFIG='release: { upload: { mode: gradle } }'
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.release.upload.mode')" = "gradle" ]
}

@test "develop, main and a tag check on Linux, Windows and macOS by default, everything else on Linux" {
  local event
  for event in "push_to develop" "push_to main" "tag 1.0.0"; do
    : >"$GITHUB_OUTPUT"
    $event
    plan
    [ "$status" -eq 0 ]
    [ "$(output_value matrix | jq --compact-output '[.[] | .["runs-on"]]')" = '["ubuntu-latest","windows-latest","macos-latest"]' ]
    [ "$(output_value matrix | jq --compact-output '[.[] | .timeout]')" = '[45,45,60]' ]
    [ "$(output_value matrix | jq --raw-output '.[0].primary')" = "true" ]
  done
  for event in pull_request "push_to feature/x"; do
    : >"$GITHUB_OUTPUT"
    $event
    plan
    [ "$status" -eq 0 ]
    [ "$(output_value matrix | jq --compact-output '[.[] | .["runs-on"]]')" = '["ubuntu-latest"]' ]
  done
}

@test "a tag asks the verdict for every runner, main only for the required ones" {
  push_to main
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value requirement | jq --compact-output '[.legs[].name]')" = '["ubuntu-latest","windows-latest"]' ]
  : >"$GITHUB_OUTPUT"
  tag 1.0.0
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value requirement | jq --compact-output '[.legs[].name]')" = '["ubuntu-latest","windows-latest","macos-latest"]' ]
}

@test "macOS holds up neither develop nor main, and a tag needs it" {
  local event
  for event in "push_to develop" "push_to main"; do
    : >"$GITHUB_OUTPUT"
    $event
    plan
    [ "$status" -eq 0 ]
    [ "$(output_value matrix | jq --compact-output '[.[].optional]')" = '[false,false,true]' ]
    [ "$(output_value required-matrix | jq --compact-output '[.[].name]')" = '["ubuntu-latest","windows-latest"]' ]
    [ "$(output_value optional-matrix | jq --compact-output '[.[].name]')" = '["macos-latest"]' ]
    grep -q 'macos-latest (optional)' "$GITHUB_STEP_SUMMARY"
  done
  : >"$GITHUB_OUTPUT"
  tag 1.0.0
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value optional-matrix)" = "[]" ]
  [ "$(output_value required-matrix | jq 'length')" = "3" ]
}

@test "a run that releases needs every runner" {
  export KW_EVENT_NAME=workflow_dispatch KW_REF=refs/heads/develop KW_REF_NAME=develop
  echo 'policy: { workflow-dispatch: { os: [ubuntu-latest, macos-latest], optional-os: [macos-latest] } }' >"$KW_CONFIG_FILE"
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value optional-matrix | jq --compact-output '[.[].name]')" = '["macos-latest"]' ]
  : >"$GITHUB_OUTPUT"
  export KW_STAGES='check, release'
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value optional-matrix)" = "[]" ]
  [ "$(output_value requirement | jq --compact-output '[.legs[].name]')" = '["ubuntu-latest","macos-latest"]' ]
}

@test "the primary runner cannot be optional, and a runner the project dropped is no error" {
  push_to develop
  echo 'policy: { push-develop: { optional-os: [ubuntu-latest] } }' >"$KW_CONFIG_FILE"
  plan
  [ "$status" -ne 0 ]
  [[ "$output" == *"optional-os: 'ubuntu-latest' is the primary runner"* ]]
  : >"$GITHUB_OUTPUT"
  echo 'policy: { push-develop: { os: [ubuntu-latest] } }' >"$KW_CONFIG_FILE"
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value optional-matrix)" = "[]" ]
  [ "$(output_value required-matrix | jq --compact-output '[.[].name]')" = '["ubuntu-latest"]' ]
}

@test "the watch of the queue outlasts the wait for an earlier check" {
  push_to develop
  plan
  [ "$status" -eq 0 ]
  [ "$(config '.run["watch-budget"]')" = "75" ]
  [ "$(config '.run["watch-timeout"]')" = "80" ]
}

@test "a further leg runs the host tests and the primary leg the whole check" {
  push_to develop
  export KW_CONFIG='check: { primary-tasks: [koverXmlReport] }'
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value matrix | jq --compact-output '[.[].tasks]')" = '[["check","koverXmlReport"],["kotlinWorkflowHostTests"],["kotlinWorkflowHostTests"]]' ]
}

@test "a project runs its whole check on every leg" {
  push_to develop
  export KW_CONFIG='check: { secondary-tasks: [check] }'
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value matrix | jq --compact-output '[.[].tasks]')" = '[["check"],["check"],["check"]]' ]
}

@test "the tasks of a further leg are part of the fingerprint" {
  push_to develop
  plan
  [ "$status" -eq 0 ]
  base="$(output_value fingerprint)"
  requirement="$(output_value requirement)"
  : >"$GITHUB_OUTPUT"
  echo 'check: { secondary-tasks: [check] }' >"$KW_CONFIG_FILE"
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value fingerprint)" != "$base" ]
  [ "$(output_value requirement)" = "$requirement" ]
}

@test "a further leg writes its cache on main only" {
  push_to develop
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value matrix | jq --compact-output '[.[]["cache-mode"]]')" = '["read-write","read-only","read-only"]' ]
  : >"$GITHUB_OUTPUT"
  push_to main
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value matrix | jq --compact-output '[.[]["cache-mode"]]')" = '["read-write","read-write","read-write"]' ]
}

@test "a pull request writes no cache on any leg" {
  pull_request
  export KW_CONFIG='policy: { pull-request: { os: [ubuntu-latest, macos-latest] } }'
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value matrix | jq --compact-output '[.[]["cache-mode"]]')" = '["read-only","read-only"]' ]
}

@test "where further legs write the cache leaves the fingerprint alone" {
  push_to develop
  plan
  [ "$status" -eq 0 ]
  base="$(output_value fingerprint)"
  : >"$GITHUB_OUTPUT"
  echo 'gradle: { cache-write-secondary: [main, develop] }' >"$KW_CONFIG_FILE"
  plan
  [ "$status" -eq 0 ]
  [ "$(output_value fingerprint)" = "$base" ]
  [ "$(output_value matrix | jq --raw-output '.[1]["cache-mode"]')" = "read-write" ]
}

@test "the number of files that go up at a time is checked" {
  push_to develop
  export KW_CONFIG='release: { upload: { threads: 0 } }'
  plan
  [ "$status" -ne 0 ]
  [[ "$output" == *"release.upload.threads: expected a whole number from 1 to 32, got 0"* ]]
}

