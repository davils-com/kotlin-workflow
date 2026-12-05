#!/usr/bin/env bats

load helpers

rule='<trust group="^com[.]davils($|([.].*))" version=".*-local-SNAPSHOT" regex="true" reason="Builds installed by kreateLocalPublish are unsigned and exist on this machine only. Every other com.davils artifact is verified by its signature."/>'

setup() {
  setup_workspace
  mkdir -p gradle
}

teardown() {
  teardown_workspace
}

# metadata <file> <entries of trusted-artifacts...>
metadata() {
  local file="$1"
  shift
  mkdir -p "$(dirname "$file")"
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<verification-metadata>'
    echo '   <configuration>'
    echo '      <trusted-artifacts>'
    echo '         <trust file=".*-sources[.]jar" regex="true"/>'
    local entry
    for entry in "$@"; do echo "         $entry"; done
    echo '      </trusted-artifacts>'
    echo '   </configuration>'
    echo '   <components>'
    echo '      <component group="org.example" name="library" version="1.0.0"/>'
    echo '   </components>'
    echo '</verification-metadata>'
  } >"$file"
}

strip() {
  KW_CONFIG="${config:-$(jq --null-input --compact-output '{"working-directory": ".", dependencies: {verification: {file: "gradle/verification-metadata.xml"}}}')}" \
    run "$repository_root/actions/local-trust/strip.sh"
}

@test "the rule is removed together with its line, and every other entry stays" {
  metadata gradle/verification-metadata.xml "$rule"
  strip
  [ "$status" -eq 0 ]
  [[ "$output" == *"Removed the trust rule for local builds 1 time(s) from ./gradle/verification-metadata.xml."* ]]
  metadata "$workspace/expected.xml"
  cmp gradle/verification-metadata.xml "$workspace/expected.xml"
}

@test "a file without the rule is left as it is" {
  metadata gradle/verification-metadata.xml
  cp gradle/verification-metadata.xml "$workspace/before.xml"
  strip
  [ "$status" -eq 0 ]
  [[ "$output" == *"carries no trust rule for local builds"* ]]
  cmp gradle/verification-metadata.xml "$workspace/before.xml"
}

@test "a checkout without verification metadata passes" {
  rmdir gradle
  strip
  [ "$status" -eq 0 ]
  [[ "$output" == *"No gradle/verification-metadata.xml in the checkout"* ]]
}

@test "the rule twice, on two lines and twice on one, is removed everywhere" {
  metadata gradle/verification-metadata.xml "$rule" "$rule$rule"
  strip
  [ "$status" -eq 0 ]
  [[ "$output" == *"3 time(s)"* ]]
  ! grep -q 'local' gradle/verification-metadata.xml
}

@test "text next to the rule on its line stays" {
  metadata gradle/verification-metadata.xml "$rule<trust file=\".*-javadoc[.]jar\" regex=\"true\"/>"
  strip
  [ "$status" -eq 0 ]
  grep -q '^         <trust file=".\*-javadoc\[.\]jar" regex="true"/>$' gradle/verification-metadata.xml
}

@test "a variant of the rule fails and stays in the file" {
  variant="${rule/kreateLocalPublish/kreateLocalPublish too}"
  metadata gradle/verification-metadata.xml "$variant"
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"::error file=./gradle/verification-metadata.xml::"*"Either a variant of the rule or stray local text"* ]]
  [[ "$output" == *"./gradle/verification-metadata.xml:6:"* ]]
  grep -qF -- "$variant" gradle/verification-metadata.xml
}

@test "a variant that claims the group of the rule without naming local versions fails" {
  metadata gradle/verification-metadata.xml '<trust group="^com[.]davils($|([.].*))" regex="true"/>'
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"still mentions local builds"* ]]
}

@test "a variant in other letter case fails" {
  metadata gradle/verification-metadata.xml '<trust group="com.davils" version=".*-LOCAL-SNAPSHOT" regex="true"/>'
  strip
  [ "$status" -eq 1 ]
}

@test "stray local text fails even next to the exact rule" {
  metadata gradle/verification-metadata.xml "$rule" '<component group="com.davils" name="kore" version="3.2.0-local-SNAPSHOT"/>'
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"Removed the trust rule for local builds 1 time(s)"* ]]
  [[ "$output" == *'version="3.2.0-local-SNAPSHOT"'* ]]
}

@test "a file with CRLF line ends loses the line of the rule and keeps its line ends" {
  metadata gradle/verification-metadata.xml "$rule"
  sed -i 's/$/\r/' gradle/verification-metadata.xml
  strip
  [ "$status" -eq 0 ]
  metadata "$workspace/expected.xml"
  sed -i 's/$/\r/' "$workspace/expected.xml"
  cmp gradle/verification-metadata.xml "$workspace/expected.xml"
}

@test "the build of the working directory and every other build of the checkout are covered" {
  config="$(jq --null-input --compact-output '{"working-directory": "library", dependencies: {verification: {file: "gradle/verification-metadata.xml"}}}')"
  rmdir gradle
  metadata library/gradle/verification-metadata.xml "$rule"
  metadata library/included/gradle/verification-metadata.xml "$rule"
  metadata smoke/gradle/verification-metadata.xml "$rule"
  strip
  [ "$status" -eq 0 ]
  [ "$(grep -c 'Removed the trust rule' <<<"$output")" = "3" ]
  ! grep -rq 'local' library smoke
}

@test "a working directory outside the searched tree is still covered" {
  mkdir -p "$workspace/outside/gradle" checkout
  metadata "$workspace/outside/gradle/verification-metadata.xml" "$rule"
  cd checkout
  config="$(jq --null-input --compact-output '{"working-directory": "../outside", dependencies: {verification: {file: "gradle/verification-metadata.xml"}}}')"
  strip
  [ "$status" -eq 0 ]
  ! grep -q 'local' "$workspace/outside/gradle/verification-metadata.xml"
}

@test "Gradle's own state and version control are not searched" {
  metadata .gradle/kreate/gradle/verification-metadata.xml '<trust version=".*-local-SNAPSHOT"/>'
  metadata .git/gradle/verification-metadata.xml '<trust version=".*-local-SNAPSHOT"/>'
  strip
  [ "$status" -eq 0 ]
}

@test "the mode of the file stays" {
  metadata gradle/verification-metadata.xml "$rule"
  chmod 600 gradle/verification-metadata.xml
  strip
  [ "$status" -eq 0 ]
  [ "$(stat -c %a gradle/verification-metadata.xml)" = "600" ]
}

@test "setup removes the rule before anything else can run Gradle, and offers no way around it" {
  steps="$(yq --output-format=json '.runs.steps' "$repository_root/actions/setup/action.yml")"
  [ "$(jq --raw-output '.[1].name' <<<"$steps")" = "Remove the trust rule for local builds" ]
  [ "$(jq --raw-output '.[1].run' <<<"$steps")" = '"$KW_ACTION_PATH/../local-trust/strip.sh"' ]
  [ "$(jq --raw-output '.[1].if // "always"' <<<"$steps")" = "always" ]
  [ "$(jq --raw-output '.[0].name' <<<"$steps")" = "Export the environment" ]
  ! jq --exit-status '.[0].run | test("gradle")' <<<"$steps"
}

@test "every job that runs Gradle removes the rule first" {
  # The actions and steps that start Gradle, and the two that remove the rule.
  local gradle='^(\$/actions/(gradle|publish|publications|reproducible|consumer-build|dependencies-regenerate|tag-check|native-stage|reports|benchmark)|gradle/actions/(dependency-submission|setup-gradle))'
  local file
  for file in "$repository_root"/.github/workflows/*.yml; do
    run jq --raw-output --arg gradle "$gradle" '
      .jobs // {} | to_entries[] | .key as $job | (.value.steps // []) as $steps
      | ([$steps | to_entries[] | select((.value.uses // "") | test($gradle)) | .key] | min) as $first
      | ([$steps | to_entries[] | select((.value.uses // "") | test("^\\$/actions/(setup|local-trust)$")) | .key] | min) as $strip
      | select($first != null and ($strip == null or $strip > $first)) | $job
    ' <(yq --output-format=json '.' "$file")
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
      echo "$(basename "$file"): $output runs Gradle before it removes the rule"
      return 1
    fi
  done
}

@test "no workflow step calls the Gradle wrapper by itself" {
  ! grep -n 'gradlew' "$repository_root"/.github/workflows/*.yml
}
