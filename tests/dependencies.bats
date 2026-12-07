#!/usr/bin/env bats

load helpers

setup() {
  setup_workspace
  export RUNNER_TEMP="$workspace/runner-temp"
  mkdir -p "$RUNNER_TEMP"
  git init --quiet --bare --initial-branch=main origin
  git clone --quiet origin checkout 2>/dev/null
  cd checkout
  git config user.name tester
  git config user.email tester@example.com
  mkdir -p gradle app src
  echo "old-lock" >app/gradle.lockfile
  echo "<verification-metadata/>" >gradle/verification-metadata.xml
  echo "fun main() {}" >src/App.kt
  git add -A
  git commit --quiet -m initial
  git push --quiet origin HEAD:main
  git checkout --quiet -b dependabot/gradle/library-2.0.0
  echo 'library = "2.0.0"' >gradle/libs.versions.toml
  git add -A
  git commit --quiet -m "build(deps): bump library"
  git push --quiet origin HEAD:dependabot/gradle/library-2.0.0
  head_sha="$(git rev-parse HEAD)"
  patch="$workspace/records.patch"
  config="$(default_config | jq --compact-output '.dependencies.lock.invocations = [["resolveAndLock", "--write-locks"]]')"
}

teardown() {
  teardown_workspace
}

gradlew() {
  cat >gradlew <<SCRIPT
#!/usr/bin/env bash
echo "\$*" >>"$workspace/gradle-invocations"
$1
SCRIPT
  chmod +x gradlew
}

regenerate() {
  KW_CONFIG="$config" KW_PATCH="$patch" run "$repository_root/actions/dependencies-regenerate/regenerate.sh"
}

apply() {
  KW_CONFIG="$config" KW_PATCH="$patch" KW_EXPECTED_SHA="${1:-$head_sha}" KW_BRANCH=dependabot/gradle/library-2.0.0 \
    KW_PUSH_URL="$workspace/origin" run "$repository_root/actions/dependencies-apply/apply.sh"
}

@test "regenerating runs the lock invocations and the verification, and patches the allowed files only" {
  gradlew 'echo new-lock >app/gradle.lockfile; echo "<verification-metadata>new</verification-metadata>" >gradle/verification-metadata.xml; echo hacked >src/App.kt'
  regenerate
  [ "$status" -eq 0 ]
  [ "$(output_value changed)" = "true" ]
  [ "$(sed -n 1p "$workspace/gradle-invocations")" = "resolveAndLock --write-locks --stacktrace --no-configuration-cache" ]
  [ "$(sed -n 2p "$workspace/gradle-invocations")" = "--write-verification-metadata sha256 check --stacktrace --no-configuration-cache" ]
  grep -q "app/gradle.lockfile" "$patch"
  grep -q "gradle/verification-metadata.xml" "$patch"
  ! grep -q "src/App.kt" "$patch"
}

@test "a new lock file is part of the patch" {
  gradlew 'mkdir -p lib; echo fresh >lib/gradle.lockfile'
  regenerate
  [ "$(output_value changed)" = "true" ]
  grep -q "lib/gradle.lockfile" "$patch"
}

@test "nothing to regenerate leaves an empty patch" {
  gradlew 'true'
  regenerate
  [ "$status" -eq 0 ]
  [ "$(output_value changed)" = "false" ]
  [ ! -s "$patch" ]
}

@test "the verification is skipped for a project without the file" {
  git rm --quiet gradle/verification-metadata.xml
  gradlew 'echo new-lock >app/gradle.lockfile'
  regenerate
  [ "$status" -eq 0 ]
  [ "$(wc -l <"$workspace/gradle-invocations" | tr -d ' ')" = "1" ]
}

@test "a build that fails while its checksums are recorded still yields the patch" {
  gradlew 'echo "<verification-metadata>new</verification-metadata>" >gradle/verification-metadata.xml; case "$*" in *write-verification*) exit 1 ;; esac'
  regenerate
  [ "$status" -eq 0 ]
  [ "$(output_value changed)" = "true" ]
  [[ "$output" == *"The build failed while its checksums were recorded"* ]]
}

local_rule='<trust group="^com[.]davils($|([.].*))" version=".*-local-SNAPSHOT" regex="true" reason="Builds installed by kreateLocalPublish are unsigned and exist on this machine only. Every other com.davils artifact is verified by its signature."/>'

# Commits verification metadata that carries the trust rule for local builds, and removes the rule
# from the working tree as actions/setup does.
commit_local_rule_and_set_up() {
  git checkout --quiet main
  printf '<verification-metadata>\n<trusted-artifacts>\n%s\n</trusted-artifacts>\n</verification-metadata>\n' "$local_rule" >gradle/verification-metadata.xml
  git commit --quiet -am "build: trust local builds"
  git push --quiet origin HEAD:main
  git checkout --quiet dependabot/gradle/library-2.0.0
  git merge --quiet --no-edit main
  head_sha="$(git rev-parse HEAD)"
  KW_CONFIG="$config" "$repository_root/actions/local-trust/strip.sh" >/dev/null
  ! grep -q -- -local-SNAPSHOT gradle/verification-metadata.xml
}

# A Gradle that records whether each invocation saw the rule, and adds a checksum to the metadata
# when it writes it, keeping everything else as Gradle does.
gradlew_seeing_the_rule() {
  gradlew 'if grep -q -- -local-SNAPSHOT gradle/verification-metadata.xml; then echo "with: $*"; else echo "without: $*"; fi >>"$(dirname "$0")/../rule-seen"
case "$*" in *write-verification*) sed -i "s|</verification-metadata>|<component name=\"library\" version=\"2.0.0\"/>\n</verification-metadata>|" gradle/verification-metadata.xml ;; esac'
}

@test "regenerating keeps the trust rule for local builds in the committed metadata" {
  commit_local_rule_and_set_up
  gradlew_seeing_the_rule
  regenerate
  [ "$status" -eq 0 ]
  [[ "$output" == *"Restored the committed "*"/gradle/verification-metadata.xml."* ]]
  [ "$(output_value changed)" = "true" ]
  grep -q '^+<component name="library" version="2.0.0"/>$' "$patch"
  ! grep -q '^-.*local-SNAPSHOT' "$patch"
  ! grep -q '^+.*local-SNAPSHOT' "$patch"
}

@test "the lock invocations run without the rule, and only the writing of the metadata sees it" {
  commit_local_rule_and_set_up
  gradlew_seeing_the_rule
  regenerate
  [ "$status" -eq 0 ]
  [ "$(sed -n 1p "$workspace/rule-seen")" = "without: resolveAndLock --write-locks --stacktrace --no-configuration-cache" ]
  [ "$(sed -n 2p "$workspace/rule-seen")" = "with: --write-verification-metadata sha256 check --stacktrace --no-configuration-cache" ]
}

@test "without the verification step the removal of the rule is not part of the patch either" {
  config="$(jq --compact-output '.dependencies.verification.enabled = false' <<<"$config")"
  commit_local_rule_and_set_up
  gradlew 'echo new-lock >app/gradle.lockfile'
  regenerate
  [ "$status" -eq 0 ]
  [ "$(output_value changed)" = "true" ]
  ! grep -q "gradle/verification-metadata.xml" "$patch"
  grep -qF -- "$local_rule" gradle/verification-metadata.xml
}

@test "an empty verification file setting puts back the metadata only, not the regenerated lock files" {
  config="$(jq --compact-output '.dependencies.verification.file = ""' <<<"$config")"
  commit_local_rule_and_set_up
  gradlew 'echo new-lock >app/gradle.lockfile'
  regenerate
  [ "$status" -eq 0 ]
  [ "$(output_value changed)" = "true" ]
  [ "$(cat app/gradle.lockfile)" = "new-lock" ]
  grep -q '^+new-lock$' "$patch"
  ! grep -q "gradle/verification-metadata.xml" "$patch"
  grep -qF -- "$local_rule" gradle/verification-metadata.xml
}

@test "metadata that a lock invocation changed after the rule was removed fails the regeneration" {
  config="$(jq --compact-output '.dependencies.verification.enabled = false' <<<"$config")"
  commit_local_rule_and_set_up
  gradlew 'echo new-lock >app/gradle.lockfile; echo "<verification-metadata>new</verification-metadata>" >gradle/verification-metadata.xml'
  regenerate
  [ "$status" -ne 0 ]
  [[ "$output" == *"changed after the trust rule was removed"* ]]
  [ ! -s "$patch" ]
}

@test "metadata that a lock invocation changed is put back before Gradle writes it anew" {
  commit_local_rule_and_set_up
  gradlew 'case "$*" in
  *write-verification*) sed -i "s|</verification-metadata>|<component name=\"library\" version=\"2.0.0\"/>\n</verification-metadata>|" gradle/verification-metadata.xml ;;
  *) echo "<verification-metadata>lock</verification-metadata>" >gradle/verification-metadata.xml ;;
esac'
  regenerate
  [ "$status" -eq 0 ]
  grep -qF -- "$local_rule" gradle/verification-metadata.xml
  ! grep -q 'lock</verification-metadata>' gradle/verification-metadata.xml
  grep -q '^+<component name="library" version="2.0.0"/>$' "$patch"
  ! grep -q '^[-+].*local-SNAPSHOT' "$patch"
}

@test "only the files the setup changed are put back" {
  commit_local_rule_and_set_up
  echo "edited" >src/App.kt
  gradlew_seeing_the_rule
  regenerate
  [ "$status" -eq 0 ]
  [ "$(cat src/App.kt)" = "edited" ]
  [ "$(jq 'length' "$RUNNER_TEMP/kotlin-workflow-local-trust/manifest.json")" = "1" ]
}

@test "a checked patch is committed and pushed to the branch of the pull request" {
  gradlew 'echo new-lock >app/gradle.lockfile'
  regenerate
  git checkout --quiet -- . && rm gradlew
  : >"$GITHUB_OUTPUT"
  apply
  [ "$status" -eq 0 ]
  [ "$(output_value pushed)" = "true" ]
  pushed="$(git --git-dir="$workspace/origin" log -1 --format='%an|%s' dependabot/gradle/library-2.0.0)"
  [ "$pushed" = "github-actions[bot]|build(deps): record locks and checksums" ]
  [ "$(git --git-dir="$workspace/origin" show dependabot/gradle/library-2.0.0:app/gradle.lockfile)" = "new-lock" ]
}

@test "a patch that touches another file is refused and nothing is pushed" {
  echo hacked >src/App.kt
  git diff --binary >"$patch"
  git checkout --quiet -- .
  apply
  [ "$status" -eq 1 ]
  [[ "$output" == *"may not change: src/App.kt"* ]]
  [ "$(git --git-dir="$workspace/origin" rev-parse dependabot/gradle/library-2.0.0)" = "$head_sha" ]
}

@test "a patch that makes a file executable is refused" {
  chmod +x app/gradle.lockfile
  git diff --binary >"$patch"
  git checkout --quiet -- .
  apply
  [ "$status" -eq 1 ]
  [[ "$output" == *"changes the mode"* ]]
}

@test "a patch that creates a symbolic link is refused" {
  mkdir lib
  ln -s ../app/gradle.lockfile lib/gradle.lockfile
  git add lib/gradle.lockfile
  git diff --cached --binary >"$patch"
  git reset --quiet && rm -r lib
  apply
  [ "$status" -eq 1 ]
  [[ "$output" == *"creates something other than a plain file"* ]]
}

@test "a patch that creates a plain lock file is applied" {
  mkdir lib
  echo new-lock >lib/gradle.lockfile
  git add lib/gradle.lockfile
  git diff --cached --binary >"$patch"
  git reset --quiet && rm -r lib
  apply
  [ "$status" -eq 0 ]
  [ "$(output_value pushed)" = "true" ]
  [ "$(git --git-dir="$workspace/origin" show dependabot/gradle/library-2.0.0:lib/gradle.lockfile)" = "new-lock" ]
}

@test "a patch that deletes a file is refused" {
  rm app/gradle.lockfile
  git diff --binary >"$patch"
  git checkout --quiet -- .
  apply
  [ "$status" -eq 1 ]
  [[ "$output" == *"renames, deletes"* ]]
}

@test "a branch that moved in the meantime is left alone" {
  echo new-lock >app/gradle.lockfile
  git diff --binary >"$patch"
  git checkout --quiet -- .
  apply 0000000000000000000000000000000000000000
  [ "$status" -eq 0 ]
  [ "$(output_value pushed)" = "false" ]
  [[ "$output" == *"The branch moved"* ]]
}

@test "an empty patch commits nothing" {
  : >"$patch"
  apply
  [ "$status" -eq 0 ]
  [ "$(output_value pushed)" = "false" ]
}
