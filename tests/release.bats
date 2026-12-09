#!/usr/bin/env bats

load helpers

setup() {
  setup_workspace
  publications='[{"path":"com/example/library","artifact":"library","task":":publishMavenPublicationToDavilsRepository"},{"path":"com/example/plugin/com.example.plugin.gradle.plugin","artifact":"com.example.plugin.gradle.plugin","task":":publishPluginMarkerMavenPublicationToDavilsRepository"}]'
}

teardown() {
  stop_repository
  teardown_workspace
}

gate_repository() {
  git init --quiet --bare --initial-branch=main origin
  git clone --quiet origin checkout 2>/dev/null
  cd checkout
  git -c user.name=t -c user.email=t@example.com commit --quiet --allow-empty -m first
  git push --quiet origin HEAD:main
  echo "version=$1" >gradle.properties
  git add gradle.properties
  git -c user.name=t -c user.email=t@example.com commit --quiet -m version
  export GITHUB_SHA
  GITHUB_SHA="$(git rev-parse HEAD)"
}

gate() {
  KW_CONFIG="$(default_config | jq --compact-output "$1")" KW_VERSION="${2:-}" run "$repository_root/actions/release-gate/gate.sh"
}

@test "the gate releases a tag that is on main and matches the declared version" {
  gate_repository 1.2.0
  git push --quiet origin HEAD:main
  gate '.' 1.2.0
  [ "$status" -eq 0 ]
  [ "$(output_value version)" = "1.2.0" ]
}

@test "the gate refuses a commit that is not on main" {
  gate_repository 1.2.0
  gate '.' 1.2.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not on main"* ]]
}

@test "the gate refuses a tag that differs from the declared version" {
  gate_repository 1.2.0
  git push --quiet origin HEAD:main
  gate '.' 1.3.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"declares version=1.2.0"* ]]
}

@test "the gate refuses a snapshot" {
  gate_repository 1.2.0
  git push --quiet origin HEAD:main
  gate '.' 1.2.0-SNAPSHOT
  [ "$status" -eq 1 ]
  [[ "$output" == *"is a snapshot"* ]]
}

@test "the gate accepts a declared snapshot version for its release tag" {
  gate_repository 1.2.0-SNAPSHOT
  git push --quiet origin HEAD:main
  gate '.' 1.2.0
  [ "$status" -eq 0 ]
}

@test "the gate rules can be switched off" {
  gate_repository 9.9.9
  gate '.release.gate.branch = "" | .release.gate["version-file"] = ""' 1.2.0
  [ "$status" -eq 0 ]
  [ "$(output_value version)" = "1.2.0" ]
}

@test "a dry run rehearses the declared version and only warns about the branch" {
  gate_repository 1.2.0
  gate '.release["dry-run"] = true'
  [ "$status" -eq 0 ]
  [ "$(output_value version)" = "1.2.0" ]
  [[ "$output" == *"A real release would stop here"* ]]
}

@test "without a tag and without a dry run there is nothing to release" {
  gate_repository 1.2.0
  gate '.'
  [ "$status" -eq 1 ]
  [[ "$output" == *"nothing to release"* ]]
}

preflight() {
  KW_PUBLICATIONS="$publications" KW_REPOSITORY_URL="$repository_url" KW_VERSION="$1" run "$repository_root/actions/publications/preflight.sh"
}

@test "the preflight returns every task while nothing is published" {
  serve_repository
  preflight 1.0.0
  [ "$status" -eq 0 ]
  [ "$(output_value tasks | jq 'length')" = "2" ]
}

@test "the preflight skips a publication that is complete" {
  serve_repository
  publish_artifact com/example/library library 1.0.0 jar
  preflight 1.0.0
  [ "$status" -eq 0 ]
  [ "$(output_value tasks | jq --raw-output '.[0]')" = ":publishPluginMarkerMavenPublicationToDavilsRepository" ]
  [ "$(output_value tasks | jq 'length')" = "1" ]
  [[ "$output" == *"complete  library 1.0.0"* ]]
}

@test "the preflight treats another released version as free" {
  serve_repository
  publish_artifact com/example/library library 0.9.0 jar
  preflight 1.0.0
  [ "$status" -eq 0 ]
  [ "$(output_value tasks | jq 'length')" = "2" ]
}

@test "the preflight stops on a publication that was uploaded half way" {
  serve_repository
  publish_artifact com/example/library library 1.0.0 jar unlisted
  preflight 1.0.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"stopped half way"* ]]
  [[ "$output" == *"com/example/library/1.0.0"* ]]
  [[ "$output" == *"release a new version"* ]]
  [[ "$output" != *"Delete"* ]]
}

@test "the preflight stops on an upload that broke off before the POM" {
  serve_repository
  mkdir -p "$workspace/repository/com/example/library/1.0.0"
  echo "klib" >"$workspace/repository/com/example/library/1.0.0/library-1.0.0.klib"
  preflight 1.0.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"partial   library 1.0.0"* ]]
  [[ "$output" == *"com/example/library/1.0.0"* ]]
}

@test "a staged upload resumes a partial publication" {
  serve_repository
  mkdir -p "$workspace/repository/com/example/library/1.0.0"
  echo "klib" >"$workspace/repository/com/example/library/1.0.0/library-1.0.0.klib"
  KW_UPLOAD_MODE=staged preflight 1.0.0
  [ "$status" -eq 0 ]
  [ "$(output_value tasks | jq 'length')" = "2" ]
  [ "$(output_value resumed)" = '["library"]' ]
}

@test "a staged upload still skips a complete publication" {
  serve_repository
  publish_artifact com/example/library library 1.0.0 jar
  KW_UPLOAD_MODE=staged preflight 1.0.0
  [ "$status" -eq 0 ]
  [ "$(output_value tasks | jq 'length')" = "1" ]
  [ "$(output_value resumed)" = '[]' ]
}

@test "the preflight refuses an unknown upload mode" {
  serve_repository
  KW_UPLOAD_MODE=fast preflight 1.0.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"expected staged or gradle"* ]]
}

@test "the preflight cannot decide when the repository does not answer" {
  KW_PUBLICATIONS="$publications" KW_REPOSITORY_URL="http://127.0.0.1:9" KW_VERSION=1.0.0 run "$repository_root/actions/publications/preflight.sh"
  [ "$status" -ne 0 ]
}

smoke() {
  KW_PUBLICATIONS="$publications" KW_REPOSITORY_URL="$repository_url" KW_VERSION=1.0.0 KW_SIGNED="${1:-true}" KW_DIRECTORY="$workspace/downloads" run "$repository_root/actions/download-release/download.sh"
}

@test "the smoke check finds a complete signed release" {
  serve_repository
  publish_artifact com/example/library library 1.0.0 jar
  publish_artifact com/example/plugin/com.example.plugin.gradle.plugin com.example.plugin.gradle.plugin 1.0.0 pom
  smoke
  [ "$status" -eq 0 ]
  [ -s "$workspace/downloads/library-1.0.0.jar" ]
  [ -s "$workspace/downloads/library-1.0.0.jar.asc" ]
  [ ! -e "$workspace/downloads/com.example.plugin.gradle.plugin-1.0.0.jar" ]
}

@test "the smoke check misses a signature" {
  serve_repository
  publish_artifact com/example/library library 1.0.0 jar
  publish_artifact com/example/plugin/com.example.plugin.gradle.plugin com.example.plugin.gradle.plugin 1.0.0 pom
  rm "$workspace/repository/com/example/library/1.0.0/library-1.0.0.jar.asc"
  smoke
  [ "$status" -eq 1 ]
  [[ "$output" == *"library-1.0.0.jar.asc is missing"* ]]
}

@test "the smoke check finds the klib of a Kotlin/Wasm publication" {
  serve_repository
  publish_artifact com/example/library-wasm-js library-wasm-js 1.0.0 klib
  publications='[{"path":"com/example/library-wasm-js","artifact":"library-wasm-js","task":":publishWasmJsPublicationToDavilsRepository"}]'
  smoke
  [ "$status" -eq 0 ]
  [ -s "$workspace/downloads/library-wasm-js-1.0.0.klib" ]
  [ -s "$workspace/downloads/library-wasm-js-1.0.0.klib.asc" ]
  [ ! -e "$workspace/downloads/library-wasm-js-1.0.0.jar" ]
}

@test "the smoke check misses the klib of a Kotlin/Wasm publication" {
  serve_repository
  publish_artifact com/example/library-wasm-js library-wasm-js 1.0.0 klib
  publications='[{"path":"com/example/library-wasm-js","artifact":"library-wasm-js","task":":publishWasmJsPublicationToDavilsRepository"}]'
  rm "$workspace/repository/com/example/library-wasm-js/1.0.0/library-wasm-js-1.0.0.klib"
  smoke
  [ "$status" -eq 1 ]
  [[ "$output" == *"library-wasm-js-1.0.0.klib is missing"* ]]
}

@test "the smoke check reads a JAR for a packaging it does not know" {
  serve_repository
  publish_artifact com/example/library library 1.0.0 jar
  publications='[{"path":"com/example/library","artifact":"library","task":":publishMavenPublicationToDavilsRepository"}]'
  echo "<project><packaging>bundle</packaging></project>" >"$workspace/repository/com/example/library/1.0.0/library-1.0.0.pom"
  smoke
  [ "$status" -eq 0 ]
  [ -s "$workspace/downloads/library-1.0.0.jar" ]
}

@test "the smoke check of an unsigned release asks for no signature" {
  serve_repository
  publish_artifact com/example/library library 1.0.0 jar
  publish_artifact com/example/plugin/com.example.plugin.gradle.plugin com.example.plugin.gradle.plugin 1.0.0 pom
  rm "$workspace"/repository/com/example/library/1.0.0/*.asc
  smoke false
  [ "$status" -eq 0 ]
}

discover() {
  KW_CONFIG="$(default_config | jq --compact-output "$1")" run "$repository_root/actions/publications/discover.sh"
}

@test "explicit discovery returns the configured publications" {
  discover ".release.publications.discovery = \"explicit\" | .release.publications.list = $publications"
  [ "$status" -eq 0 ]
  [ "$(output_value publications | jq 'length')" = "2" ]
}

@test "explicit discovery refuses an incomplete entry" {
  discover '.release.publications.discovery = "explicit" | .release.publications.list = [{"path": "com/example/library"}]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"needs a path, an artifact and a task"* ]]
}

@test "automatic discovery reads the publications Gradle prints" {
  fake_gradlew
  export FAKE_GRADLE_OUTPUT='KW|com/example/library|library|1.0.0|:publishMavenPublicationToDavilsRepository'
  discover '.'
  [ "$status" -eq 0 ]
  [ "$(output_value publications | jq --raw-output '.[0].task')" = ":publishMavenPublicationToDavilsRepository" ]
  grep -q -- "-PkotlinWorkflow.repository=Davils" "$workspace/gradle-invocations"
}

@test "a build without publications cannot be released" {
  fake_gradlew
  discover '.'
  [ "$status" -eq 1 ]
  [[ "$output" == *"no publication to release"* ]]
}

publish() {
  KW_CONFIG="$(default_config | jq --compact-output "${1:-.}")" KW_TASKS='[":a:publish", ":b:publish"]' run "$repository_root/actions/publish/publish.sh"
}

@test "a snapshot upload carries the token and the snapshot switch, and no signing key" {
  fake_gradlew
  export KW_MAVEN_USERNAME=name KW_MAVEN_PASSWORD=secret KW_SNAPSHOT=true KW_SIGNING_KEY=key
  publish
  [ "$status" -eq 0 ]
  grep -q "DAVILS_MAVEN_NAME=name" "$workspace/gradle-environment"
  grep -q "DAVILS_MAVEN_SECRET=secret" "$workspace/gradle-environment"
  grep -q "KREATE_SNAPSHOT=true" "$workspace/gradle-environment"
  ! grep -q "signingInMemoryKey" "$workspace/gradle-environment"
}

@test "a release upload through Gradle signs and runs every task on its own, without the configuration cache" {
  fake_gradlew
  export KW_MAVEN_USERNAME=name KW_MAVEN_PASSWORD=secret KW_SIGNING_KEY=key KW_SIGNING_KEY_ID=id KW_SIGNING_PASSWORD=pass
  publish '.release.upload.mode = "gradle"'
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$workspace/gradle-invocations" | tr -d ' ')" = "2" ]
  [ "$(sed -n 1p "$workspace/gradle-invocations")" = ":a:publish --stacktrace --no-configuration-cache" ]
  grep -q "ORG_GRADLE_PROJECT_signingInMemoryKey=key" "$workspace/gradle-environment"
  ! grep -q "KREATE_SNAPSHOT" "$workspace/gradle-environment"
}

@test "the token reaches the build under the names the project configures" {
  fake_gradlew
  export KW_MAVEN_USERNAME=name KW_MAVEN_PASSWORD=secret KW_SNAPSHOT=true
  publish '.publish["username-env"] = "CUSTOM_USER" | .publish["password-env"] = "CUSTOM_PASS"'
  [ "$status" -eq 0 ]
  grep -q "CUSTOM_USER=name" "$workspace/gradle-environment"
}

@test "an empty token stops the upload before Gradle runs" {
  fake_gradlew
  export KW_MAVEN_USERNAME= KW_MAVEN_PASSWORD=secret KW_SNAPSHOT=true
  publish
  [ "$status" -eq 1 ]
  [[ "$output" == *"The repository token is empty"* ]]
  [ ! -e "$workspace/gradle-invocations" ]
}

@test "a release without a signing key stops unless signing is switched off" {
  fake_gradlew
  export KW_MAVEN_USERNAME=name KW_MAVEN_PASSWORD=secret
  publish
  [ "$status" -eq 1 ]
  [[ "$output" == *"The signing key is empty"* ]]
  publish '.release.sign = false | .release.upload.mode = "gradle"'
  [ "$status" -eq 0 ]
}

@test "an invalid variable name is refused" {
  fake_gradlew
  export KW_MAVEN_USERNAME=name KW_MAVEN_PASSWORD=secret
  publish '.publish["username-env"] = "BAD NAME"'
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a valid name"* ]]
}

# A Gradle wrapper that fails the first $FAKE_GRADLE_FAILURES invocations.
failing_gradlew() {
  fake_gradlew
  cat >"$workspace/gradlew-failing" <<'SCRIPT'
#!/usr/bin/env bash
here="$(dirname "$0")"
"$here/gradlew-real" "$@"
count=$(( $(cat "$here/gradle-failures" 2>/dev/null || echo 0) + 1 ))
echo "$count" >"$here/gradle-failures"
if [ "$count" -le "${FAKE_GRADLE_FAILURES:-0}" ]; then echo "Connection reset by peer" >&2; exit 1; fi
SCRIPT
  mv "$workspace/gradlew" "$workspace/gradlew-real"
  mv "$workspace/gradlew-failing" "$workspace/gradlew"
  chmod +x "$workspace/gradlew"
}

@test "an upload through Gradle that failed is tried again" {
  failing_gradlew
  export KW_MAVEN_USERNAME=name KW_MAVEN_PASSWORD=secret KW_SNAPSHOT=true KW_RETRY_DELAY=0 FAKE_GRADLE_FAILURES=2
  publish
  [ "$status" -eq 0 ]
  [ "$(grep -c '^:a:publish ' "$workspace/gradle-invocations")" = "3" ]
  [ "$(grep -c '^:b:publish ' "$workspace/gradle-invocations")" = "1" ]
  [[ "$output" == *"::warning:::a:publish failed, trying again (2 of 2)."* ]]
}

@test "an upload through Gradle stops after its retries" {
  failing_gradlew
  export KW_MAVEN_USERNAME=name KW_MAVEN_PASSWORD=secret KW_SNAPSHOT=true KW_RETRY_DELAY=0 FAKE_GRADLE_FAILURES=9
  publish '.publish.retries = 1'
  [ "$status" -eq 1 ]
  [[ "$output" == *":a:publish failed 2 times."* ]]
  ! grep -q '^:b:publish' "$workspace/gradle-invocations"
}

# A Gradle wrapper that publishes into the staging directory it is given, as Gradle would.
staging_gradlew() {
  fake_gradlew
  cat >>"$workspace/gradlew" <<'SCRIPT'
staging=""
for argument in "$@"; do
  case "$argument" in -PkotlinWorkflow.stagingDirectory=*) staging="${argument#*=}" ;; esac
done
if [ -n "$staging" ]; then
  directory="$staging/com/example/library/1.0.0"
  mkdir -p "$directory"
  echo "jar" >"$directory/library-1.0.0.jar"
  echo "<project/>" >"$directory/library-1.0.0.pom"
  echo "<metadata><versioning><versions><version>1.0.0</version></versions></versioning></metadata>" >"$staging/com/example/library/maven-metadata.xml"
fi
SCRIPT
}

staged_publish() {
  KW_CONFIG="$(default_config | jq --compact-output --arg url "$repository_url" ".publish.repository[\"releases-url\"] = \$url | ${1:-.}")" \
    KW_TASKS='[":publishMavenPublicationToDavilsRepository"]' \
    KW_PUBLICATIONS='[{"path":"com/example/library","artifact":"library","task":":publishMavenPublicationToDavilsRepository"},{"path":"com/example/other","artifact":"other","task":":publishOtherPublicationToDavilsRepository"}]' \
    KW_VERSION=1.0.0 KW_RETRIES=1 KW_BACKOFF_SECONDS=0 \
    run "$repository_root/actions/publish/publish.sh"
}

@test "a staged release publishes into a directory with the signing key and without the token, then uploads it" {
  staging_gradlew
  serve_release_repository
  export KW_MAVEN_USERNAME=deployer KW_MAVEN_PASSWORD=s3cret KW_SIGNING_KEY=key
  staged_publish
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$workspace/gradle-invocations" | tr -d ' ')" = "1" ]
  invocation="$(cat "$workspace/gradle-invocations")"
  [[ "$invocation" == ":publishMavenPublicationToKwStagingRepository --stacktrace --no-configuration-cache --init-script $repository_root/actions/publish/staging.init.gradle.kts -PkotlinWorkflow.stagingDirectory=$workspace/build/kotlin-workflow/staging" ]]
  grep -q "ORG_GRADLE_PROJECT_signingInMemoryKey=key" "$workspace/gradle-environment"
  ! grep -q "DAVILS_MAVEN_" "$workspace/gradle-environment"
  [ "$(cat "$workspace/served/com/example/library/1.0.0/library-1.0.0.jar")" = "jar" ]
  grep -q '<version>1.0.0</version>' "$workspace/served/com/example/library/maven-metadata.xml"
  # Only the publications of the tasks go up.
  [ ! -e "$workspace/served/com/example/other" ]
}

@test "a staged release publishes every task in one invocation" {
  staging_gradlew
  serve_release_repository
  export KW_MAVEN_USERNAME=deployer KW_MAVEN_PASSWORD=s3cret KW_SIGNING_KEY=key
  KW_CONFIG="$(default_config | jq --compact-output --arg url "$repository_url" '.publish.repository["releases-url"] = $url')" \
    KW_TASKS='[":publishMavenPublicationToDavilsRepository", ":publishOtherPublicationToDavilsRepository"]' \
    KW_PUBLICATIONS='[{"path":"com/example/library","artifact":"library","task":":publishMavenPublicationToDavilsRepository"}]' \
    KW_VERSION=1.0.0 KW_RETRIES=1 KW_BACKOFF_SECONDS=0 \
    run "$repository_root/actions/publish/publish.sh"
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$workspace/gradle-invocations" | tr -d ' ')" = "1" ]
  [[ "$(cat "$workspace/gradle-invocations")" == ":publishMavenPublicationToKwStagingRepository :publishOtherPublicationToKwStagingRepository --stacktrace "* ]]
}

@test "a staged release refuses a task that uploads elsewhere" {
  staging_gradlew
  serve_release_repository
  export KW_MAVEN_USERNAME=deployer KW_MAVEN_PASSWORD=s3cret KW_SIGNING_KEY=key
  KW_CONFIG="$(default_config | jq --compact-output '.')" KW_TASKS='[":publishMavenPublicationToOtherRepository"]' \
    KW_PUBLICATIONS='[]' KW_VERSION=1.0.0 run "$repository_root/actions/publish/publish.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not upload to the repository Davils, so it cannot be staged"* ]]
  [ ! -e "$workspace/gradle-invocations" ]
}

@test "a staged release with nothing left to upload runs nothing" {
  staging_gradlew
  export KW_MAVEN_USERNAME=deployer KW_MAVEN_PASSWORD=s3cret KW_SIGNING_KEY=key
  KW_CONFIG="$(default_config | jq --compact-output '.')" KW_TASKS='[]' run "$repository_root/actions/publish/publish.sh"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Nothing left to upload."* ]]
  [ ! -e "$workspace/gradle-invocations" ]
}
