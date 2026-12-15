#!/usr/bin/env bats

load helpers

setup() {
  setup_workspace
  mkdir -p actions/a scripts
  export KW_ROOT="$workspace"
}

teardown() {
  teardown_workspace
}

script() {
  printf '#!/usr/bin/env bash\nset -euo pipefail\n%s\n' "$1" >actions/a/run.sh
}

check() {
  run "$repository_root/scripts/check-portability.sh"
}

@test "a script of bash 3.2 passes" {
  script 'unique=()
while IFS= read -r entry; do unique+=("$entry"); done < <(printf "%s\n" a b a | awk "!seen[\$0]++")'
  check
  [ "$status" -eq 0 ]
  [[ "$output" == *"Every script runs on bash 3.2."* ]]
}

@test "mapfile is refused with its line" {
  script 'mapfile -t lines < <(printf "a\n")'
  check
  [ "$status" -eq 1 ]
  [[ "$output" == *"actions/a/run.sh:3: needs a bash newer than the 3.2 of macOS"* ]]
}

@test "readarray, associative arrays and case conversion are refused" {
  script 'readarray -t lines <file
declare -A seen
lower="${name,,}"'
  check
  [ "$status" -eq 1 ]
  [[ "$output" == *"run.sh:3:"* ]]
  [[ "$output" == *"run.sh:4:"* ]]
  [[ "$output" == *"run.sh:5:"* ]]
}

@test "a word in a comment is no use of it" {
  script '# mapfile is not on macOS, so this reads line by line.
while IFS= read -r line; do :; done <file'
  check
  [ "$status" -eq 0 ]
}
