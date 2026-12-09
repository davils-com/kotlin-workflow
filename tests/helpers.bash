# Shared helpers of the script tests.

repository_root="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"

setup_workspace() {
  workspace="$(mktemp -d)"
  export GITHUB_OUTPUT="$workspace/output"
  export GITHUB_STEP_SUMMARY="$workspace/summary"
  # The gradle.properties of the Gradle user home is read too, so not the one of this machine.
  export GRADLE_USER_HOME="$workspace/gradle-home"
  : >"$GITHUB_OUTPUT"
  : >"$GITHUB_STEP_SUMMARY"
  cd "$workspace"
}

teardown_workspace() {
  rm -rf "$workspace"
}

output_value() {
  sed -n "s/^$1=//p" "$GITHUB_OUTPUT" | tail -n 1
}

# A stand-in for the Gradle wrapper that records what it was asked to run and with which secrets.
fake_gradlew() {
  cat >"$workspace/gradlew" <<'SCRIPT'
#!/usr/bin/env bash
echo "$*" >>"$(dirname "$0")/gradle-invocations"
env | grep -E '^(DAVILS_MAVEN_|KREATE_SNAPSHOT|ORG_GRADLE_PROJECT_signing|CUSTOM_|GITHUB_TOKEN=|KW_GITHUB_TOKEN=)' | sort >>"$(dirname "$0")/gradle-environment" || true
if [ -n "${FAKE_GRADLE_OUTPUT:-}" ]; then printf '%s\n' "$FAKE_GRADLE_OUTPUT"; fi
SCRIPT
  chmod +x "$workspace/gradlew"
}

# Serves $workspace/repository over HTTP and sets $repository_url.
serve_repository() {
  mkdir -p "$workspace/repository"
  local port
  port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
  python3 -m http.server "$port" --bind 127.0.0.1 --directory "$workspace/repository" >/dev/null 2>&1 &
  server_pid=$!
  repository_url="http://127.0.0.1:$port"
  local attempt
  for attempt in 1 2 3 4 5 6 7 8 9 10; do
    if curl --silent --output /dev/null "$repository_url/"; then return 0; fi
    sleep 0.2
  done
  return 1
}

stop_repository() {
  if [ -n "${server_pid:-}" ]; then kill "$server_pid" 2>/dev/null || true; fi
  if [ -n "${stub_pid:-}" ]; then kill "$stub_pid" 2>/dev/null || true; fi
}

# Serves $workspace/served as a release repository that takes uploads (tests/repository.py) with
# the token deployer:s3cret, and sets $repository_url.
serve_release_repository() {
  mkdir -p "$workspace/served"
  python3 -I "$repository_root/tests/repository.py" "$workspace/served" "$workspace/port" "deployer:s3cret" &
  stub_pid=$!
  local attempt
  for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    if [ -s "$workspace/port" ]; then break; fi
    sleep 0.1
  done
  repository_url="http://127.0.0.1:$(cat "$workspace/port")"
}

# publish_artifact <path> <artifact> <version> <packaging> [listed]
publish_artifact() {
  local directory="$workspace/repository/$1/$3"
  mkdir -p "$directory"
  echo "<project><packaging>$4</packaging></project>" >"$directory/$2-$3.pom"
  echo "signature" >"$directory/$2-$3.pom.asc"
  if [ "$4" != "pom" ]; then
    echo "$4" >"$directory/$2-$3.$4"
    echo "signature" >"$directory/$2-$3.$4.asc"
  fi
  if [ "${5:-listed}" = "listed" ]; then
    echo "<metadata><versioning><versions><version>$3</version></versions></versioning></metadata>" \
      >"$workspace/repository/$1/maven-metadata.xml"
  fi
}

default_config() {
  yq --output-format=json '.' "$repository_root/actions/plan/defaults.yml"
}

# A stand-in for the GitHub CLI on the PATH. `gh api <endpoint>` answers with the file
# $workspace/gh/<endpoint without its query>.answer; when the n-th call of an endpoint finds
# <endpoint>.<n>.answer, it answers with that instead, so that a run can change between two looks. An
# endpoint without a file fails as the API would. Every call is recorded in $workspace/gh-calls.
fake_gh() {
  mkdir -p "$workspace/bin" "$workspace/gh"
  cat >"$workspace/bin/gh" <<'SCRIPT'
#!/usr/bin/env bash
root="$(cd "$(dirname "$0")/.." && pwd)"
echo "$*" >>"$root/gh-calls"
if [ "${1:-}" != "api" ]; then echo "fake gh: only api is supported" >&2; exit 2; fi
shift
endpoint=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --header | -H | --jq | -q | --method | -X) shift 2 ;;
    --paginate | --slurp) shift ;;
    -*) shift ;;
    *) endpoint="$1"; shift ;;
  esac
done
path="${endpoint%%\?*}"
file="$root/gh/$path"
counter="$root/gh-count/$path.count"
mkdir -p "$(dirname "$counter")"
count=$(( $(cat "$counter" 2>/dev/null || echo 0) + 1 ))
echo "$count" >"$counter"
# An <endpoint>.exit file makes the call fail with its code after it answered, as gh does on an
# error of the API or of a later page.
code="$(cat "$file.exit" 2>/dev/null || echo 0)"
if [ -f "$file.$count.answer" ]; then cat "$file.$count.answer"; exit "$code"; fi
if [ -f "$file.answer" ]; then cat "$file.answer"; exit "$code"; fi
echo "gh: Not Found (HTTP 404)" >&2
exit 1
SCRIPT
  chmod +x "$workspace/bin/gh"
  export PATH="$workspace/bin:$PATH"
}

# gh_answer <endpoint> [call] writes the answer of an endpoint from standard input.
gh_answer() {
  local file="$workspace/gh/$1${2:+.$2}.answer"
  mkdir -p "$(dirname "$file")"
  cat >"$file"
}

# gh_calls <endpoint> counts how often an endpoint was asked.
gh_calls() {
  cat "$workspace/gh-count/$1.count" 2>/dev/null || echo 0
}
