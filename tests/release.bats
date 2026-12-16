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

# many_publications <count> publishes <count> libraries with a JAR and sets $publications to them.
many_publications() {
  local index
  publications="[]"
  for index in $(seq 1 "$1"); do
    publish_artifact "com/example/library-$index" "library-$index" 1.0.0 jar
    publications="$(jq --compact-output --arg i "$index" '. + [{path: "com/example/library-\($i)", artifact: "library-\($i)", task: ":p\($i)"}]' <<<"$publications")"
  done
}

@test "the smoke check downloads the publications side by side and finds every file" {
  serve_repository
  many_publications 12
  KW_PARALLEL=4 smoke
  [ "$status" -eq 0 ]
  [ "$(find "$workspace/downloads" -name '*.jar' | wc -l | tr -d ' ')" = "12" ]
  [ "$(find "$workspace/downloads" -name '*.jar.asc' | wc -l | tr -d ' ')" = "12" ]
  [ "$(find "$workspace/downloads" -name '*.pom' | wc -l | tr -d ' ')" = "12" ]
}

@test "a file missing from one publication fails the smoke check after every other was downloaded" {
  serve_repository
  many_publications 12
  rm "$workspace/repository/com/example/library-3/1.0.0/library-3-1.0.0.jar"
  KW_PARALLEL=4 smoke
  [ "$status" -eq 1 ]
  [[ "$output" == *"library-3-1.0.0.jar is missing"* ]]
  [[ "$output" == *"The release is incomplete"* ]]
  [ -s "$workspace/downloads/library-12-1.0.0.jar" ]
}

@test "the smoke check of a release without publications downloads nothing" {
  serve_repository
  publications='[]'
  smoke
  [ "$status" -eq 0 ]
}

# A stand-in for `gh attestation`. Each line of $workspace/attestations/<id>.jsonl is one bundle:
# {"type": <predicate type>, "signer": <owner/name>, "repo": <owner/name>, "subjects": [<names>]},
# naming the artifacts by their file name in place of a digest. download writes every bundle of the
# requested type that names the artifact into the current directory, as gh does; verify reads the
# bundles of --bundle, or all of them without, and passes when one of the type, the signer and the
# repository names the artifact. $workspace/no-root makes trusted-root fail, $workspace/no-download
# every download. Every call is recorded
# in $workspace/gh-calls.
fake_gh_attestation() {
  mkdir -p "$workspace/bin" "$workspace/attestations"
  cat >"$workspace/bin/gh" <<'SCRIPT'
#!/usr/bin/env bash
root="$(cd "$(dirname "$0")/.." && pwd)"
echo "$*" >>"$root/gh-calls"
[ "$1" = "attestation" ] || exit 2
command="$2"
shift 2
artifact="" repo="" signer="" type="https://slsa.dev/provenance/v1" bundle="" trusted=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) repo="$2"; shift 2 ;;
    --signer-repo) signer="$2"; shift 2 ;;
    --predicate-type) type="$2"; shift 2 ;;
    --bundle) bundle="$2"; shift 2 ;;
    --custom-trusted-root) trusted="$2"; shift 2 ;;
    -*) shift 2 ;;
    *) artifact="$1"; shift ;;
  esac
done
name="$(basename "$artifact")"
case "$command" in
  trusted-root)
    if [ -e "$root/no-root" ]; then echo "no root" >&2; exit 1; fi
    echo '{"root": true}' ;;
  download)
    if [ -e "$root/no-download" ]; then echo "download failed" >&2; exit 1; fi
    found="$(cat "$root"/attestations/*.jsonl 2>/dev/null \
      | jq --compact-output --arg n "$name" --arg t "$type" --arg r "$repo" 'select(.type == $t and .repo == $r and (.subjects | index($n)))')"
    if [ -z "$found" ]; then echo "HTTP 404: Not Found" >&2; exit 1; fi
    printf '%s\n' "$found" >"sha256:$name.jsonl" ;;
  verify)
    if [ -n "$bundle" ]; then
      [ -s "$trusted" ] || { echo "no trusted root" >&2; exit 1; }
      source="$bundle"
    else
      source="$(cat "$root"/attestations/*.jsonl 2>/dev/null)"
      source="$(printf '%s\n' "$source" >"$root/online.jsonl"; echo "$root/online.jsonl")"
    fi
    if jq --exit-status --slurp --arg n "$name" --arg t "$type" --arg s "$signer" --arg r "$repo" \
      'any(.[]; .type == $t and .signer == $s and .repo == $r and (.subjects | index($n)))' "$source" >/dev/null; then
      exit 0
    fi
    echo "verification failed" >&2
    exit 1 ;;
  *) exit 2 ;;
esac
SCRIPT
  chmod +x "$workspace/bin/gh"
  export PATH="$workspace/bin:$PATH"
  mkdir -p "$workspace/release"
}

# attestation <id> <type> <signer> <artifact>... records one bundle that names the artifacts.
attestation() {
  local id="$1" type="$2" signer="$3"
  shift 3
  jq --null-input --compact-output --arg t "$type" --arg s "$signer" '{type: $t, signer: $s, repo: "example/library", subjects: $ARGS.positional}' \
    --args "$@" >>"$workspace/attestations/$id.jsonl"
}

provenance=https://slsa.dev/provenance/v1
test_result=https://in-toto.io/attestation/test-result/v0.1

verify_attestations() {
  KW_DIRECTORY="$workspace/release" KW_REPOSITORY=example/library KW_SIGNER=davils-com/kotlin-workflow \
    KW_PREDICATE_TYPE="${1:-$provenance}" run "$repository_root/actions/verify-attestations/verify.sh"
}

calls_of() {
  grep -c "^attestation $1" "$workspace/gh-calls" || true
}

@test "every served artifact is verified offline against the bundles of one download" {
  fake_gh_attestation
  touch "$workspace/release/a-1.0.0.jar" "$workspace/release/b-1.0.0.klib" "$workspace/release/c-1.0.0.aar" "$workspace/release/d-1.0.0.war"
  touch "$workspace/release/a-1.0.0.pom" "$workspace/release/a-1.0.0.jar.asc"
  attestation run "$provenance" davils-com/kotlin-workflow a-1.0.0.jar b-1.0.0.klib c-1.0.0.aar d-1.0.0.war
  verify_attestations
  [ "$status" -eq 0 ]
  [[ "$output" == *"Verified 4 artifact(s) against $provenance, 0 of them online."* ]]
  [ "$(calls_of trusted-root)" = "1" ]
  [ "$(calls_of download)" = "1" ]
  [ "$(grep -c -- '--bundle' "$workspace/gh-calls")" = "$(calls_of verify)" ]
  grep -q -- "--repo example/library --signer-repo davils-com/kotlin-workflow --predicate-type $provenance" "$workspace/gh-calls"
  ! grep -q 'a-1.0.0.pom\|jar.asc' "$workspace/gh-calls"
}

@test "an artifact that another attestation names adds its bundles to the pool" {
  fake_gh_attestation
  touch "$workspace/release/a-1.0.0.jar" "$workspace/release/b-1.0.0.jar" "$workspace/release/c-1.0.0.jar"
  attestation first "$provenance" davils-com/kotlin-workflow a-1.0.0.jar b-1.0.0.jar
  attestation resumed "$provenance" davils-com/kotlin-workflow c-1.0.0.jar
  verify_attestations
  [ "$status" -eq 0 ]
  [[ "$output" == *"Verified 3 artifact(s)"* ]]
  [ "$(calls_of download)" = "2" ]
}

@test "an artifact without an attestation fails the verification after every other was verified" {
  fake_gh_attestation
  touch "$workspace/release/a-1.0.0.jar" "$workspace/release/b-1.0.0.jar" "$workspace/release/c-1.0.0.jar"
  attestation run "$provenance" davils-com/kotlin-workflow a-1.0.0.jar c-1.0.0.jar
  verify_attestations
  [ "$status" -eq 1 ]
  [[ "$output" == *"::error::b-1.0.0.jar carries no attestation of $provenance"* ]]
  [[ "$output" == *"Verified 2 artifact(s)"* ]]
  [[ "$output" == *"1 artifact(s) failed"* ]]
}

@test "an attestation of another signer or of another predicate type does not count" {
  fake_gh_attestation
  touch "$workspace/release/a-1.0.0.jar"
  attestation stranger "$provenance" someone/else a-1.0.0.jar
  attestation run "$provenance" davils-com/kotlin-workflow a-1.0.0.jar
  verify_attestations "$test_result"
  [ "$status" -eq 1 ]
  [[ "$output" == *"a-1.0.0.jar carries no attestation of $test_result"* ]]

  : >"$workspace/attestations/run.jsonl"
  verify_attestations
  [ "$status" -eq 1 ]
  [[ "$output" == *"a-1.0.0.jar carries no attestation of $provenance that davils-com/kotlin-workflow signed"* ]]
}

@test "the check attestation is verified against bundles of its own predicate type" {
  fake_gh_attestation
  touch "$workspace/release/a-1.0.0.jar" "$workspace/release/b-1.0.0.klib"
  attestation provenance "$provenance" davils-com/kotlin-workflow a-1.0.0.jar b-1.0.0.klib
  attestation check "$test_result" davils-com/kotlin-workflow a-1.0.0.jar b-1.0.0.klib
  verify_attestations "$test_result"
  [ "$status" -eq 0 ]
  [ "$(calls_of download)" = "1" ]
  grep -q -- "download .*--predicate-type $test_result" "$workspace/gh-calls"
}

@test "without the trusted root every artifact is verified online" {
  fake_gh_attestation
  touch "$workspace/no-root" "$workspace/release/a-1.0.0.jar" "$workspace/release/b-1.0.0.jar"
  attestation run "$provenance" davils-com/kotlin-workflow a-1.0.0.jar b-1.0.0.jar
  verify_attestations
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not be downloaded; every artifact is verified online"* ]]
  [[ "$output" == *"Verified 2 artifact(s) against $provenance, 2 of them online."* ]]
  [ "$(calls_of download)" = "0" ]
  ! grep -q -- '--bundle' "$workspace/gh-calls"
}

@test "an artifact whose bundles cannot be downloaded is verified online" {
  fake_gh_attestation
  touch "$workspace/release/a-1.0.0.jar"
  attestation run "$provenance" davils-com/kotlin-workflow a-1.0.0.jar
  touch "$workspace/no-download"
  verify_attestations
  [ "$status" -eq 0 ]
  [[ "$output" == *"1 of them online"* ]]
}

@test "a release without artifacts verifies nothing" {
  fake_gh_attestation
  touch "$workspace/release/bom-1.0.0.pom"
  verify_attestations
  [ "$status" -eq 0 ]
  [[ "$output" == *"Verified 0 artifact(s)"* ]]
}

# released <job> <context> prints whether a job of release.yml starts.
released() {
  python3 -I "$repository_root/tests/expression.py" "$(yq ".jobs.\"$1\".if" "$repository_root/.github/workflows/release.yml")" "$2"
}

# release_context <smoke result> [jq filter over the configuration]
release_context() {
  jq --null-input --compact-output --arg smoke "$1" --argjson config "$(default_config | jq --compact-output "${2:-.}")" '
    {results: {plan: "skipped", gate: "success", preflight: "success", publish: "success", smoke: $smoke},
     inputs: {plan: ($config | tojson), verdict: ""},
     github: {ref_type: "tag"}}'
}

@test "the GitHub release waits for the consumer check and follows only a passed or a switched off one" {
  [ "$(yq '.jobs."github-release".needs | contains(["smoke"])' "$repository_root/.github/workflows/release.yml")" = "true" ]
  [ "$(released github-release "$(release_context success)")" = "true" ]
  [ "$(released github-release "$(release_context skipped)")" = "true" ]
  [ "$(released github-release "$(release_context failure)")" = "false" ]
  # A consumer check that ran out of time ends as cancelled.
  [ "$(released github-release "$(release_context cancelled)")" = "false" ]
  [ "$(released github-release "$(release_context success '.release["github-release"].enabled = false')")" = "false" ]
  [ "$(released github-release "$(release_context success | jq --compact-output '.github.ref_type = "branch"')")" = "false" ]
  [ "$(released github-release "$(release_context success | jq --compact-output '.results.publish = "failure"')")" = "false" ]
}

@test "the consumer check follows a published release unless it is switched off" {
  [ "$(released smoke "$(release_context skipped)")" = "true" ]
  [ "$(released smoke "$(release_context skipped '.release.smoke.enabled = false')")" = "false" ]
  [ "$(released smoke "$(release_context skipped '.release["dry-run"] = true')")" = "false" ]
  [ "$(released smoke "$(release_context skipped | jq --compact-output '.results.publish = "failure"')")" = "false" ]
}

@test "the consumer check takes its timeout from timeout.smoke" {
  [ "$(yq '.jobs.smoke.timeout-minutes' "$repository_root/.github/workflows/release.yml")" = '${{ fromJSON(inputs.plan || needs.plan.outputs.config).timeout.smoke }}' ]
  [ "$(default_config | jq '.timeout.smoke')" = "30" ]
  [ "$(yq '.jobs.smoke.steps[] | select(.name == "Verify the provenance of the served artifacts") | .uses' "$repository_root/.github/workflows/release.yml")" = '$/actions/verify-attestations' ]
  [ "$(yq '.jobs.smoke.steps[] | select(.name == "Verify the check attestation of the served artifacts") | .with.predicate-type' "$repository_root/.github/workflows/release.yml")" = 'https://in-toto.io/attestation/test-result/v0.1' ]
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
