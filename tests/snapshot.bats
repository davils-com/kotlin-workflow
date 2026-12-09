#!/usr/bin/env bats

load helpers

setup() {
  setup_workspace
  staging="$workspace/staging"
  cd "$workspace"
}

teardown() {
  stop_repository
  teardown_workspace
}

# A Gradle wrapper for the stage: it lists two publications, and publishes a snapshot into the
# staging directory it is given, numbered one past the version metadata found there.
stage_gradlew() {
  fake_gradlew
  cat >>"$workspace/gradlew" <<'SCRIPT'
case " $* " in
  *" :broken:kotlinWorkflowPublications "*)
    echo "Task 'kotlinWorkflowPublications' not found in project ':broken'." >&2
    exit 1
    ;;
  *"kotlinWorkflowPublications "*)
    echo "KW|com/example/library|library|1.0.0-SNAPSHOT|:publishKotlinMultiplatformPublicationToKwStagingRepository"
    echo "KW|com/example/library-jvm|library-jvm|1.0.0-SNAPSHOT|:publishJvmPublicationToKwStagingRepository"
    exit 0
    ;;
esac
staging=""
for argument in "$@"; do
  case "$argument" in -PkotlinWorkflow.stagingDirectory=*) staging="${argument#*=}" ;; esac
done
for artifact in library library-jvm; do
  directory="$staging/com/example/$artifact/1.0.0-SNAPSHOT"
  mkdir -p "$directory"
  build=1
  if [ -f "$directory/maven-metadata.xml" ]; then
    build=$(( $(sed -n 's:.*<buildNumber>\([0-9]*\)</buildNumber>.*:\1:p' "$directory/maven-metadata.xml") + 1 ))
  fi
  echo "jar" >"$directory/$artifact-1.0.0-20261209.120000-$build.jar"
  echo "<metadata><buildNumber>$build</buildNumber></metadata>" >"$directory/maven-metadata.xml"
  echo "<metadata/>" >"$staging/com/example/$artifact/maven-metadata.xml"
done
SCRIPT
}

stage() {
  KW_CONFIG="$(default_config | jq --compact-output --arg url "$repository_url" \
      ".publish.repository[\"snapshots-url\"] = \$url | .publish.tasks = [\"publishAllPublicationsToDavilsRepository\"] | ${1:-.}")" \
    KW_STAGING_DIRECTORY="$staging" KW_CONFIGURATION_CACHE=true \
    run "$repository_root/actions/snapshot-stage/stage.sh"
}

@test "the stage counts the build on from the metadata of the repository, without a token" {
  serve_release_repository
  mkdir -p "$workspace/served/com/example/library/1.0.0-SNAPSHOT"
  echo "<metadata><buildNumber>41</buildNumber></metadata>" >"$workspace/served/com/example/library/1.0.0-SNAPSHOT/maven-metadata.xml"
  echo "<metadata><artifactId>library</artifactId></metadata>" >"$workspace/served/com/example/library/maven-metadata.xml"
  stage_gradlew
  stage
  [ "$status" -eq 0 ]
  [ -f "$staging/com/example/library/1.0.0-SNAPSHOT/library-1.0.0-20261209.120000-42.jar" ]
  [ -f "$staging/com/example/library-jvm/1.0.0-SNAPSHOT/library-jvm-1.0.0-20261209.120000-1.jar" ]
  # The listing without the configuration cache, the snapshot with it, in one invocation.
  [[ "$(sed -n 1p "$workspace/gradle-invocations")" == "kotlinWorkflowPublications "*"-PkotlinWorkflow.repository=KwStaging --stacktrace --no-configuration-cache --quiet" ]]
  [ "$(sed -n 2p "$workspace/gradle-invocations")" = "publishAllPublicationsToKwStagingRepository --stacktrace --configuration-cache --init-script $repository_root/actions/publish/staging.init.gradle.kts -PkotlinWorkflow.stagingDirectory=$staging" ]
  ! grep -q '^PUT' "$workspace/served/.requests"
  ! grep -q 'Authorization' "$workspace/served/.requests"
  grep -q "^directory=$staging\$" "$GITHUB_OUTPUT"
}

@test "a composite build lists the publications of the projects that publish.tasks name" {
  serve_release_repository
  mkdir -p "$workspace/served/com/example/library/1.0.0-SNAPSHOT"
  echo "<metadata><buildNumber>6</buildNumber></metadata>" >"$workspace/served/com/example/library/1.0.0-SNAPSHOT/maven-metadata.xml"
  stage_gradlew
  stage '.publish.tasks = [":plugin:publishAllPublicationsToDavilsRepository", ":plugin:publishMarkerPublicationToDavilsRepository", ":rules:publishAllPublicationsToDavilsRepository"]'
  [ "$status" -eq 0 ]
  [[ "$(sed -n 1p "$workspace/gradle-invocations")" == ":plugin:kotlinWorkflowPublications :rules:kotlinWorkflowPublications --init-script "* ]]
  [ -f "$staging/com/example/library/1.0.0-SNAPSHOT/library-1.0.0-20261209.120000-7.jar" ]
}

@test "a list of publications that fails leaves the builds counted from 1 and still stages" {
  serve_release_repository
  mkdir -p "$workspace/served/com/example/library/1.0.0-SNAPSHOT"
  echo "<metadata><buildNumber>6</buildNumber></metadata>" >"$workspace/served/com/example/library/1.0.0-SNAPSHOT/maven-metadata.xml"
  stage_gradlew
  stage '.publish.tasks = [":broken:publishAllPublicationsToDavilsRepository"]'
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not be listed (:broken:kotlinWorkflowPublications)"* ]]
  [ -f "$staging/com/example/library/1.0.0-SNAPSHOT/library-1.0.0-20261209.120000-1.jar" ]
}

@test "a repository that wants a token for reading leaves the builds counted from 1" {
  stage_gradlew
  # A plain file server answers 404 to everything; a directory that refuses reads answers 401.
  python3 -I - "$workspace/port401" <<'PYTHON' &
import http.server, sys
class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(401); self.send_header("Content-Length", "0"); self.end_headers()
    def log_message(self, *args): pass
server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
open(sys.argv[1], "w").write(str(server.server_address[1]))
server.serve_forever()
PYTHON
  stub_pid=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$workspace/port401" ] && break; sleep 0.1; done
  repository_url="http://127.0.0.1:$(cat "$workspace/port401")"
  stage
  [ "$status" -eq 0 ]
  [[ "$output" == *"cannot be read without a token"* ]]
  [ -f "$staging/com/example/library/1.0.0-SNAPSHOT/library-1.0.0-20261209.120000-1.jar" ]
}

@test "the stage refuses a task that uploads elsewhere" {
  serve_release_repository
  stage_gradlew
  stage '.publish.tasks = ["publishToMavenLocal"]'
  [ "$status" -eq 1 ]
  [[ "$output" == *"does not upload to the repository Davils, so it cannot be staged"* ]]
}

@test "a staged snapshot goes up without Gradle" {
  KW_STUB_SNAPSHOTS=true serve_release_repository
  mkdir -p "$staging/com/example/library/1.0.0-SNAPSHOT"
  echo jar >"$staging/com/example/library/1.0.0-SNAPSHOT/library-1.0.0-20261209.120000-3.jar"
  echo "<metadata/>" >"$staging/com/example/library/1.0.0-SNAPSHOT/maven-metadata.xml"
  echo "<metadata/>" >"$staging/com/example/library/maven-metadata.xml"
  fake_gradlew
  KW_CONFIG="$(default_config | jq --compact-output --arg url "$repository_url" '.publish.repository["snapshots-url"] = $url')" \
    KW_STAGED="$staging" KW_MAVEN_USERNAME=deployer KW_MAVEN_PASSWORD=s3cret \
    run "$repository_root/actions/snapshot-upload/upload.sh"
  [ "$status" -eq 0 ]
  [ ! -e "$workspace/gradle-invocations" ]
  diff -r --exclude=.requests "$staging" "$workspace/served"
}

@test "a staged snapshot needs the repository token" {
  KW_CONFIG="$(default_config)" KW_STAGED="$staging" run "$repository_root/actions/snapshot-upload/upload.sh"
  [ "$status" -eq 1 ]
  [[ "$output" == *"The repository token is empty."* ]]
}

@test "the upload of a snapshot starts no build" {
  ! grep -E '(^|[^A-Za-z0-9_./-])(\./)?gradlew?(\.bat)?([[:space:]"]|$)' \
    "$repository_root"/actions/snapshot-upload/* "$repository_root/actions/publish/upload-staged.sh" "$repository_root/actions/publish/upload_staged.py"
}
