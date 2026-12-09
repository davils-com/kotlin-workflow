#!/usr/bin/env bats

load helpers

rule='<trust group="^com[.]davils($|([.].*))" version=".*-local-SNAPSHOT" regex="true" reason="Builds installed by kreateLocalPublish are unsigned and exist on this machine only. Every other com.davils artifact is verified by its signature."/>'

setup() {
  setup_workspace
  export RUNNER_TEMP="$workspace/runner-temp"
  mkdir -p "$RUNNER_TEMP" checkout/gradle
  cd checkout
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
    echo '<verification-metadata xmlns="https://schema.gradle.org/dependency-verification">'
    echo '   <configuration>'
    echo '      <trusted-artifacts>'
    echo '         <trust file=".*-sources[.]jar" regex="true"/>'
    local entry
    for entry in "$@"; do echo "         $entry"; done
    echo '      </trusted-artifacts>'
    echo '      <trusted-keys>'
    echo '         <trusted-key id="36F578E8AD2D4391E0FA6C18154C625FAD370063" group="^com[.]davils($|([.].*))" regex="true"/>'
    echo '      </trusted-keys>'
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

restore() {
  run "$repository_root/actions/local-trust/restore.sh" "$@"
}

# local_trust <python> [argument...]: runs <python> with local_trust.py imported as local_trust and
# the arguments from sys.argv[2] on.
local_trust() {
  run python3 -I -B -c "import sys; sys.path.insert(0, sys.argv[1]); import local_trust; $1" "$repository_root/actions/local-trust" "${@:2}"
}

# verify_metadata <file> <text>: sets <verify-metadata> of <file> to <text>, which is not escaped.
verify_metadata() {
  sed -i "s|<configuration>|<configuration>\n      <verify-metadata>${2//&/\\&}</verify-metadata>|" "$1"
}

# add_rule <file> <expected>: inserts the rule as the last entry of <trusted-artifacts>, as a
# developer copies it, opening the block when the file has none, and writes to <expected> what the
# file should be once the rule is removed again.
add_rule() {
  python3 - "$1" "$2" "$rule" <<'PYTHON'
import sys
path, expected, rule = sys.argv[1:4]
with open(path, encoding="utf-8") as handle:
    text = handle.read()
if "</trusted-artifacts>" not in text:
    text = text.replace("   </configuration>", "      <trusted-artifacts>\n      </trusted-artifacts>\n   </configuration>", 1)
with open(expected, "w", encoding="utf-8") as handle:
    handle.write(text)
text = text.replace("</trusted-artifacts>", "   " + rule + "\n      </trusted-artifacts>", 1)
with open(path, "w", encoding="utf-8") as handle:
    handle.write(text)
PYTHON
}

@test "the verification metadata of every Davils library passes with the rule, which is removed" {
  local fixture name
  for fixture in "$repository_root"/tests/fixtures/verification-metadata/*.xml; do
    name="$(basename "$fixture" .xml)"
    rm -rf gradle "$RUNNER_TEMP"/*
    mkdir gradle
    cp "$fixture" gradle/verification-metadata.xml
    add_rule gradle/verification-metadata.xml "$workspace/expected.xml"
    strip
    if [ "$status" -ne 0 ]; then
      echo "$name: $output"
      return 1
    fi
    if ! cmp --quiet gradle/verification-metadata.xml "$workspace/expected.xml"; then
      echo "$name: the removal left more than the rule's line changed"
      diff "$workspace/expected.xml" gradle/verification-metadata.xml || true
      return 1
    fi
  done
  [ "$(find "$repository_root/tests/fixtures/verification-metadata" -name '*.xml' | wc -l)" -ge 22 ]
}

@test "the verification metadata of every Davils library passes as it is committed" {
  local fixture
  for fixture in "$repository_root"/tests/fixtures/verification-metadata/*.xml; do
    cp "$fixture" gradle/verification-metadata.xml
    strip
    if [ "$status" -ne 0 ]; then
      echo "$(basename "$fixture"): $output"
      return 1
    fi
  done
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
  [ ! -e "$RUNNER_TEMP/kotlin-workflow-local-trust/manifest.json" ]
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

@test "a file with CRLF line ends loses the line of the rule and keeps its line ends" {
  metadata gradle/verification-metadata.xml "$rule"
  sed -i 's/$/\r/' gradle/verification-metadata.xml
  strip
  [ "$status" -eq 0 ]
  metadata "$workspace/expected.xml"
  sed -i 's/$/\r/' "$workspace/expected.xml"
  cmp gradle/verification-metadata.xml "$workspace/expected.xml"
}

@test "every variant of the rule that Gradle honours is refused" {
  local variants=(
    '<trust group="^com[.]davils($|([.].*))" version=".*&#45;local-SNAPSHOT" regex="true"/>'
    '<trust group="^com[.]davils($|([.].*))" version=".*&#x2D;local-SNAPSHOT" regex="true"/>'
    '<trust group="^com&#x5B;.]davils($|([.].*))" version=".*-local-SNAPSHOT" regex="true"/>'
    '<trust group="^com[.]davils($|([.].*))" version=".*-local-.*" regex="true"/>'
    '<trust group="^com[.]davils($|([.].*))" version=".*local-SNAPSHOT" regex="true"/>'
    '<trust group="^com[.]davils($|([.].*))" version=".*-loca[l]-SNAPSHOT" regex="true"/>'
    '<trust group="^com[.]davils($|([.].*))" version=".*-local-SNAPSHOT" regex="TRUE"/>'
    '<trust group="^com[.]davils($|([.].*))" version=".*-local-SNAPSHOT" regex="tRuE"/>'
    '<trust group="^com[.]davils($|([.].*))" version=".*-local-SNAPSHOT" regex="true" reason="Mine."/>'
    '<trust group="com.davils" name="kore" version="3.2.0-local-SNAPSHOT"/>'
    '<trust group="com.davils.kreate" version="1.0.0-LOCAL-SNAPSHOT"/>'
    '<trust version=".*-local-SNAPSHOT" regex="true"/>'
    '<trust group="^com[.].*" regex="true"/>'
    '<trust group="com.davils"/>'
    '<trust regex="true"/>'
    '<trust/>'
    '<trust file=".*[.]pom" regex="true"/>'
    '<trust file="kore-3.2.0-local-SNAPSHOT.jar"/>'
    '<trust group="\Qcom.davils\E" regex="true"/>'
    '<trust group="org[.]example|com[.]davils" regex="true"/>'
    '<trust group="^(?!org).*" regex="true"/>'
    '<trust group="(?i)COM[.]DAVILS" regex="true"/>'
    '<trust group="com[.]dav[i&amp;&amp;[a-z]]ls" regex="true"/>'
    '<trust group="^c?om[.]davils.*" regex="true"/>'
    '<trust x:group="org.example" group="com.davils"/>'
    '<trust group="com.davils" file="lib-1.0.0-local-SNAPSHOT.klib"/>'
    '<trust group="(?!com\.davils).*|com\.davils\.zz.*" regex="true"/>'
    '<trust group="^(?!com[.]davils).*|com[.]davils[.]zz" regex="true"/>'
    '<trust group="(?!com\.davils){0}com\.davils\.zz.*" regex="true"/>'
    '<trust group="(?!com\.davils)?com\.davils\.zz" regex="true"/>'
    '<trust group="(?!com\.davils$)com\.davils\.zz.*" regex="true"/>'
    '<trust group="com[.]davils[.]q.*" regex="true"/>'
    '<trust group="org[.]example|com[.]davils[.]q.*" regex="true"/>'
    '<trust group="com[.]davilsx?[.]q.*" regex="true"/>'
    '<trust group="com.davils" version=".*-local-SNAPSHO[T[T]]" regex="true"/>'
  )
  local variant
  for variant in "${variants[@]}"; do
    metadata gradle/verification-metadata.xml "$variant"
    strip
    if [ "$status" -ne 1 ] || [[ "$output" != *"admits a local build"* ]]; then
      echo "not refused: $variant"
      echo "$output"
      return 1
    fi
  done
}

@test "a lookahead proves nothing next to an alternation, under a quantifier or with an anchor inside" {
  local group
  for group in '(?!com\.davils).*|com\.davils\.zz.*' '^(?!com[.]davils).*|com[.]davils[.]zz' \
    '(?!com\.davils){0}com\.davils\.zz.*' '(?!com\.davils)?com\.davils\.zz' '(?!com\.davils$)com\.davils\.zz.*'; do
    local_trust "print(local_trust.proven_closed({'group': sys.argv[2], 'regex': 'true'}))" "$group"
    if [ "$status" -ne 0 ] || [ "$output" = "None" ]; then
      echo "taken as proof: $group"
      echo "$output"
      return 1
    fi
  done
  local_trust "print(local_trust.proven_closed({'group': '^(?!com[.]davils).*', 'regex': 'true'}))"
  [ "$output" = "None" ]
}

@test "the sample check refuses a local build even when the proofs are wrong" {
  local_trust "local_trust.PROOFS = tuple((name, lambda value, regex: True) for name, _ in local_trust.PROOFS)
print(local_trust.admits_a_local_build({'group': '^com[.]davils(\$|([.].*))', 'version': '.*-local-SNAPSHOT', 'regex': 'true'}))"
  [ "$status" -eq 0 ]
  [[ "$output" == "it matches a local build such as com.davils:lib:1.0.0-local-SNAPSHOT" ]]
}

@test "character classes with an intersection or a nested class are not read" {
  local pattern
  for pattern in 'com[.]dav[i&&[a-z]]ls' 'com[.]dav[i&&i]ls' 'SNAPSHO[T[T]]' 'SNAPSHO[[T]]'; do
    local_trust "
try:
    local_trust.tokens(sys.argv[2])
    print('read')
except local_trust.Unknown:
    print('unknown')" "$pattern"
    if [ "$output" != "unknown" ]; then
      echo "read: $pattern"
      return 1
    fi
  done
}

@test "only XML 1.0 is read, and the line breaks of XML 1.1 are refused" {
  metadata gradle/verification-metadata.xml '<trust group="(?!com\.davils).*|com\.davils\.zz.*" regex="true"/>'
  sed -i 's/version="1.0"/version="1.1"/' gradle/verification-metadata.xml
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"it declares XML 1.1; only XML 1.0 is read"* ]]

  local character
  for character in $'\xc2\x85' $'\xe2\x80\xa8'; do
    metadata gradle/verification-metadata.xml "<trust group=\"org.example\" reason=\"a${character}b\"/>"
    strip
    if [ "$status" -ne 1 ] || [[ "$output" != *"which XML 1.1 reads as a line break"* ]]; then
      echo "not refused: $(printf '%s' "$character" | od -An -tx1)"
      echo "$output"
      return 1
    fi
  done
}

@test "directories reached through a link are covered, each once" {
  rmdir gradle
  metadata config/gradle-files/verification-metadata.xml "$rule"
  ln -s config/gradle-files gradle
  mkdir -p app
  ln -s ../config/gradle-files app/gradle
  metadata "$workspace/external/build/gradle/verification-metadata.xml" "$rule"
  ln -s "$workspace/external" included
  ln -s .. app/loop
  strip
  [ "$status" -eq 0 ]
  [ "$(grep -c 'Removed the trust rule' <<<"$output")" = "2" ]
  ! grep -q 'local' config/gradle-files/verification-metadata.xml
  ! grep -q 'local' "$workspace/external/build/gradle/verification-metadata.xml"
}

@test "the root build above a working directory in a subproject is covered" {
  metadata "$workspace/outside/gradle/verification-metadata.xml" "$rule"
  mkdir -p "$workspace/outside/app"
  config="$(jq --null-input --compact-output '{"working-directory": "../outside/app", dependencies: {verification: {file: "gradle/verification-metadata.xml"}}}')"
  strip
  [ "$status" -eq 0 ]
  ! grep -q 'local' "$workspace/outside/gradle/verification-metadata.xml"
  echo 'org.gradle.dependency.verification=off' >"$workspace/outside/gradle.properties"
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"switches dependency verification off"* ]]
}

@test "while verify-metadata is off, a file name proves nothing" {
  local entry='<trust file=".*-javadoc[.]jar" regex="true"/>'
  metadata gradle/verification-metadata.xml "$entry"
  verify_metadata gradle/verification-metadata.xml true
  strip
  [ "$status" -eq 0 ]
  local value
  for value in false ' true ' 'tr<!-- -->ue' 'tr&#117;e' ''; do
    metadata gradle/verification-metadata.xml "$entry"
    verify_metadata gradle/verification-metadata.xml "$value"
    strip
    if [ "$status" -ne 1 ] || [[ "$output" != *"proves nothing while verify-metadata is off"* ]]; then
      echo "not refused with verify-metadata '$value'"
      echo "$output"
      return 1
    fi
  done
  metadata gradle/verification-metadata.xml '<trust group="org.example" file=".*-javadoc[.]jar" regex="true"/>' "$rule"
  verify_metadata gradle/verification-metadata.xml false
  sed -i "/-sources\[.\]jar/d" gradle/verification-metadata.xml
  strip
  [ "$status" -eq 0 ]
}

@test "the gradle.properties of the Gradle user home may not switch dependency verification off" {
  metadata gradle/verification-metadata.xml "$rule"
  mkdir -p "$GRADLE_USER_HOME"
  echo 'org.gradle.dependency.verification=lenient' >"$GRADLE_USER_HOME/gradle.properties"
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"$GRADLE_USER_HOME/gradle.properties"*"switches dependency verification off"* ]]
  unset GRADLE_USER_HOME
  export HOME="$workspace/home"
  mkdir -p "$HOME/.gradle"
  echo 'org.gradle.dependency.verification=off' >"$HOME/.gradle/gradle.properties"
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"$HOME/.gradle/gradle.properties"* ]]
}

@test "without RUNNER_TEMP the copies go to a directory of their own, which is removed" {
  unset RUNNER_TEMP
  export TMPDIR="$workspace/tmp"
  mkdir -p "$TMPDIR" "$workspace/bin"
  # A mktemp that records the directories it makes.
  printf '#!/usr/bin/env bash\nset -e\nmade="$(%q "$@")"\necho "$made" >>%q\necho "$made"\n' \
    "$(command -v mktemp)" "$workspace/made" >"$workspace/bin/mktemp"
  chmod +x "$workspace/bin/mktemp"
  metadata gradle/verification-metadata.xml "$rule"
  PATH="$workspace/bin:$PATH" strip
  [ "$status" -eq 0 ]
  ! grep -q 'local' gradle/verification-metadata.xml
  [ "$(wc -l <"$workspace/made")" = "1" ]
  [[ "$(cat "$workspace/made")" == "$TMPDIR/"* ]]
  [ -z "$(ls -A "$TMPDIR")" ]
  restore
  [ "$status" -eq 0 ]
  [[ "$output" == *"nothing to put back"* ]]
}

@test "Python modules beside the scripts or on PYTHONPATH are not loaded" {
  mkdir -p "$workspace/modules"
  local module
  for module in json re hashlib argparse; do
    printf 'open("%s", "w").close()\nraise SystemExit(7)\n' "$workspace/loaded-$module" >"$workspace/modules/$module.py"
  done
  metadata gradle/verification-metadata.xml "$rule"
  PYTHONPATH="$workspace/modules" strip
  [ "$status" -eq 0 ]
  [ -z "$(find "$workspace" -maxdepth 1 -name 'loaded-*')" ]
}

@test "a processing instruction that the removal of the rule ends early is refused" {
  local loose="${rule/<trust group=/<trust  group=}"
  local victim='<trust group="com.davils" name="victim2" version="1.0.0"/>'
  # Before the removal the instruction hides the entry and a variant of the rule; after it, the
  # entry is real and the variant sits in a comment.
  metadata gradle/verification-metadata.xml "<?k a?$rule>$victim<!--?>$loose -->"
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"processing instruction <?k ...?>"* ]]
  # The other way round, the variant of the rule comes to light.
  metadata gradle/verification-metadata.xml "<?k a?$rule>$loose<!--?> -->"
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"processing instruction"* ]]
}

@test "a processing instruction is refused even where it hides nothing" {
  metadata gradle/verification-metadata.xml '<?k harmless?>'
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"processing instruction <?k ...?>"* ]]
  metadata gradle/verification-metadata.xml "$rule" '<?xml-stylesheet href="a.xsl"?>'
  strip
  [ "$status" -eq 1 ]
}

@test "the file without the rule reads as before but for the rule's entries" {
  local victim='<trust group="com.davils" name="victim2" version="1.0.0"/>'
  # A comment that the removal of the rule closes early reveals the entry after it.
  metadata gradle/verification-metadata.xml "<!-- -$rule-> $victim -->"
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"changes more of the file than the rule's entries"* ]]
  # The same entry written openly passes, and so does the rule's text inside a comment, whose
  # removal changes nothing Gradle reads.
  metadata gradle/verification-metadata.xml "$victim" "<!-- $rule -->" "$rule"
  strip
  [ "$status" -eq 0 ]
  [ "$(grep -c 'victim2' gradle/verification-metadata.xml)" = "1" ]
  # Only the elements the removal takes out are left out of the comparison: a copy of the rule in
  # other spacing stays, reads as before, and is refused as what it is.
  metadata gradle/verification-metadata.xml "$rule" "${rule/<trust group=/<trust  group=}"
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"admits a local build"* ]]
  [[ "$output" != *"changes more of the file"* ]]
}

@test "a refused entry is named with its file and line" {
  metadata gradle/verification-metadata.xml '<trust group="com.davils" version=".*-local-.*" regex="true"/>'
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *'::error::./gradle/verification-metadata.xml:6: <trust group="com.davils" version=".*-local-.*" regex="true"/> admits a local build'* ]]
  [[ "$output" == *"Copy the trust rule verbatim"* ]]
}

@test "entries that keep local builds out pass, the safe forms of Kreate among them" {
  local entries=(
    '<trust file=".*-javadoc[.]jar" regex="true" reason="Documentation jars are fetched by the IDE only and never enter a build."/>'
    '<trust file=".*-sources[.]jar" regex="true"/>'
    '<trust group="gradle" name="gradle" file="gradle-.*-src[.]zip" regex="true"/>'
    '<trust group="^(?!com[.]davils).*" file=".*-javadoc[.]jar" regex="true"/>'
    '<trust group="^(?!com[.]davils).*" regex="true"/>'
    '<trust group="^org[.]example($|([.].*))" regex="true"/>'
    '<trust group="org.example" name="library" version="1.0.0"/>'
    '<trust group="com.davilsx" regex="false"/>'
    '<trust group="^com[.]davilsx.*" regex="true"/>'
    '<trust group="com.davils" version=".*-RELEASE" regex="true"/>'
    '<trust group="com.davils" version="1.0.0"/>'
    '<trust group="com.davils" version="1[.]0[.]0" regex="true"/>'
    '<trust group="com.davils" file="kore-3.2.0.jar"/>'
  )
  local entry
  for entry in "${entries[@]}"; do
    metadata gradle/verification-metadata.xml "$entry"
    strip
    if [ "$status" -ne 0 ]; then
      echo "refused: $entry"
      echo "$output"
      return 1
    fi
  done
}

@test "the regex attribute is read like Boolean.parseBoolean, and anything but true means literal" {
  # Literally the group com[.]davils, which no group is.
  metadata gradle/verification-metadata.xml '<trust group="com[.]davils" regex="yes"/>'
  strip
  [ "$status" -eq 0 ]
  metadata gradle/verification-metadata.xml '<trust group="com[.]davils" regex="True"/>'
  strip
  [ "$status" -eq 1 ]
  # Not ASCII: read both ways, and as a pattern it admits.
  metadata gradle/verification-metadata.xml '<trust group="com[.]davils" regex="trüe"/>'
  strip
  [ "$status" -eq 1 ]
}

@test "the rule written over two lines is not removed and is refused" {
  metadata gradle/verification-metadata.xml "${rule/ version=/
            version=}"
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"carries no trust rule for local builds"* ]]
  [[ "$output" == *"admits a local build"* ]]
}

@test "files that are not UTF-8 are refused, and the rule in them is not taken as removed" {
  metadata gradle/verification-metadata.xml "$rule"
  sed -i 's/encoding="UTF-8"/encoding="UTF-16"/' gradle/verification-metadata.xml
  iconv -f UTF-8 -t UTF-16 gradle/verification-metadata.xml >"$workspace/utf16.xml"
  cp "$workspace/utf16.xml" gradle/verification-metadata.xml
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"UTF-16 byte order mark"* ]]

  iconv -f UTF-16 -t UTF-16LE "$workspace/utf16.xml" >gradle/verification-metadata.xml
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"NUL byte"* ]]

  printf '\x00\x00\xfe\xff' >gradle/verification-metadata.xml
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"UTF-32 byte order mark"* ]]

  metadata gradle/verification-metadata.xml "$rule"
  sed -i 's/encoding="UTF-8"/encoding="ISO-8859-1"/' gradle/verification-metadata.xml
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"declares the encoding ISO-8859-1"* ]]

  metadata gradle/verification-metadata.xml
  printf '<!-- \xe9 -->\n' >>gradle/verification-metadata.xml
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not UTF-8"* ]]
}

@test "a UTF-8 byte order mark is fine" {
  metadata gradle/verification-metadata.xml "$rule"
  printf '\xef\xbb\xbf' | cat - gradle/verification-metadata.xml >"$workspace/bom.xml"
  cp "$workspace/bom.xml" gradle/verification-metadata.xml
  strip
  [ "$status" -eq 0 ]
  ! grep -q 'local' gradle/verification-metadata.xml
}

@test "a DOCTYPE and a file that is no XML are refused" {
  metadata gradle/verification-metadata.xml
  sed -i '1a <!DOCTYPE verification-metadata [<!ENTITY local "-local-SNAPSHOT">]>' gradle/verification-metadata.xml
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"declares a DOCTYPE"* ]]

  echo '<verification-metadata><trust' >gradle/verification-metadata.xml
  strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"no well-formed XML"* ]]
}

@test "paths with a line break or a tab are found" {
  metadata $'line\nbreak/gradle/verification-metadata.xml' "$rule"
  metadata $'tab\there/gradle/verification-metadata.xml' "$rule"
  strip
  [ "$status" -eq 0 ]
  ! grep -q 'local' $'line\nbreak/gradle/verification-metadata.xml'
  ! grep -q 'local' $'tab\there/gradle/verification-metadata.xml'
}

@test "the count does not depend on the locale, also for text outside ASCII" {
  metadata gradle/verification-metadata.xml "$rule" '<!-- Überprüft: 日本語 -->' "$rule"
  LC_ALL=C strip
  [ "$status" -eq 0 ]
  [[ "$output" == *"2 time(s)"* ]]
  grep -q 'Überprüft: 日本語' gradle/verification-metadata.xml
}

@test "the name of the file and of its directory are matched in any letter case" {
  rmdir gradle
  metadata Gradle/Verification-Metadata.xml "$rule"
  strip
  [ "$status" -eq 0 ]
  ! grep -q 'local' Gradle/Verification-Metadata.xml
}

@test "every build of the checkout is covered" {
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

@test "the working directory is covered when the walk of the checkout does not reach it" {
  metadata "$workspace/outside/gradle/verification-metadata.xml" "$rule"
  config="$(jq --null-input --compact-output '{"working-directory": "../outside", dependencies: {verification: {file: ""}}}')"
  strip
  [ "$status" -eq 0 ]
  [ "$(grep -c 'Removed the trust rule' <<<"$output")" = "1" ]
  ! grep -q 'local' "$workspace/outside/gradle/verification-metadata.xml"
}

@test "the verification file of the configuration is covered wherever it lies" {
  metadata "$workspace/elsewhere/checksums.xml" "$rule"
  config="$(jq --null-input --compact-output '{"working-directory": "../elsewhere", dependencies: {verification: {file: "checksums.xml"}}}')"
  strip
  [ "$status" -eq 0 ]
  ! grep -q 'local' "$workspace/elsewhere/checksums.xml"
}

@test "Gradle's own state and version control are not searched" {
  metadata .gradle/kreate/gradle/verification-metadata.xml '<trust version=".*-local-SNAPSHOT" regex="true"/>'
  metadata .git/gradle/verification-metadata.xml '<trust version=".*-local-SNAPSHOT" regex="true"/>'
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

@test "gradle.properties may not switch dependency verification off" {
  metadata gradle/verification-metadata.xml "$rule"
  echo 'org.gradle.dependency.verification=strict' >gradle.properties
  strip
  [ "$status" -eq 0 ]
  local setting
  for setting in 'org.gradle.dependency.verification=off' 'org.gradle.dependency.verification = lenient' \
    'org.gradle.dependency.verification:off' 'org.gradle.dependency.verification off' \
    'org.gradle.dependency.verification=off' $'org.gradle.dependency.\\\n    verification=off'; do
    printf '%s\n' "$setting" >gradle.properties
    strip
    if [ "$status" -ne 1 ] || [[ "$output" != *"switches dependency verification off"* ]]; then
      echo "not refused: $setting"
      echo "$output"
      return 1
    fi
  done
  printf '# org.gradle.dependency.verification=off\n' >gradle.properties
  strip
  [ "$status" -eq 0 ]
}

@test "the files the rule was removed from are recorded, and put back exactly" {
  metadata gradle/verification-metadata.xml "$rule"
  cp gradle/verification-metadata.xml "$workspace/committed.xml"
  metadata other/gradle/verification-metadata.xml
  strip
  [ "$status" -eq 0 ]
  [ "$(jq 'length' "$RUNNER_TEMP/kotlin-workflow-local-trust/manifest.json")" = "1" ]
  restore
  [ "$status" -eq 0 ]
  [[ "$output" == *"Restored the committed"* ]]
  cmp gradle/verification-metadata.xml "$workspace/committed.xml"
}

@test "a file that changed after the removal is not put back, unless Gradle writes it anew" {
  metadata gradle/verification-metadata.xml "$rule"
  cp gradle/verification-metadata.xml "$workspace/committed.xml"
  strip
  echo '<!-- changed -->' >>gradle/verification-metadata.xml
  restore
  [ "$status" -eq 1 ]
  [[ "$output" == *"changed after the trust rule was removed"* ]]
  grep -q 'changed' gradle/verification-metadata.xml

  restore --rewritten gradle/verification-metadata.xml
  [ "$status" -eq 0 ]
  cmp gradle/verification-metadata.xml "$workspace/committed.xml"
}

@test "without Python 3 the job fails, and a python3 that is no Python gives way to python" {
  mkdir -p "$workspace/bin"
  printf '#!/usr/bin/env bash\necho "Python was not found; run without arguments to install from the Microsoft Store" >&2\nexit 9009\n' \
    >"$workspace/bin/python3"
  chmod +x "$workspace/bin/python3"
  ln -s "$(command -v python3)" "$workspace/bin/python"
  metadata gradle/verification-metadata.xml "$rule"
  PATH="$workspace/bin:$PATH" strip
  [ "$status" -eq 0 ]
  ! grep -q 'local' gradle/verification-metadata.xml

  rm "$workspace/bin/python"
  cp "$workspace/bin/python3" "$workspace/bin/python"
  cp "$workspace/bin/python3" "$workspace/bin/py"
  metadata gradle/verification-metadata.xml "$rule"
  PATH="$workspace/bin:$PATH" strip
  [ "$status" -eq 1 ]
  [[ "$output" == *"No Python 3.8 or newer"* ]]
  grep -q 'local' gradle/verification-metadata.xml
}

@test "setup removes the rule first, before the environment of the project, and offers no way around it" {
  steps="$(yq --output-format=json '.runs.steps' "$repository_root/actions/setup/action.yml")"
  [ "$(jq --raw-output '.[0].name' <<<"$steps")" = "Remove the trust rule for local builds" ]
  [ "$(jq --raw-output '.[0].run' <<<"$steps")" = '"$KW_ACTION_PATH/../local-trust/strip.sh"' ]
  [ "$(jq --raw-output '.[0].if // "always"' <<<"$steps")" = "always" ]
  [ "$(jq --raw-output '.[0].env | keys | join(",")' <<<"$steps")" = "KW_ACTION_PATH,KW_CONFIG" ]
  [ "$(jq --raw-output '.[1].name' <<<"$steps")" = "Export the environment" ]
}

# Every step of the workflows that starts Gradle, as {job, index, if} per workflow file: a step of
# an action whose scripts start Gradle, the dependency graph action, or a run that calls Gradle.
# Only the files that run something count: a script or an action.yml. A word such as the upload
# mode "gradle" in plan.jq or in the defaults starts nothing.
gradle_launchers() {
  local actions
  actions="$(cd "$repository_root/actions" && find . -type f \( -name '*.sh' -o -name '*.ps1' -o -name '*.py' -o -name action.yml \) -print0 \
    | xargs -0 grep -l -E '(^|[^A-Za-z0-9_./-])(\./)?gradlew?(\.bat)?([[:space:]"]|$)' \
    | cut -d / -f 2 | sort -u | grep -v -x -e setup -e local-trust | paste -s -d '|' -)"
  [ -n "$actions" ]
  echo "^(\\\$/actions/($actions)|gradle/actions/(dependency-submission|setup-gradle))(@|$)"
}

# unguarded_launchers <launchers> <workflow as JSON>: every step that starts Gradle without a
# removal of the rule before it in its job that runs whenever the step does, as "<job>, step <n>".
unguarded_launchers() {
  jq --raw-output --arg launchers "$1" '
    def starts_gradle:
      ((.uses // "") | test($launchers))
      or ((.run // "") | test("(^|[\\s;&|(])(\\./)?gradlew?(\\.bat)?(\\s|$)"));
    def removes_rule: (.uses // "") | test("^\\$/actions/(setup|local-trust)$");
    .jobs // {} | to_entries[] | .key as $job | [.value.steps // [] | to_entries[]] as $steps
    | $steps[] | select(.value | starts_gradle) | .key as $at | .value.if as $condition
    | select([$steps[] | select(.key < $at and (.value | removes_rule)
                                and (.value.if == null or .value.if == $condition))] | length == 0)
    | "\($job), step \($at + 1) (\(.value.name // .value.uses // .value.run))"
  ' "$2"
}

@test "the launcher detection knows the actions that start Gradle" {
  run gradle_launchers
  [ "$status" -eq 0 ]
  local action
  for action in gradle publish publications reproducible consumer-build dependencies-regenerate tag-check; do
    [[ "$output" == *"$action"* ]]
  done
}

@test "every step that runs Gradle follows a removal of the rule that runs whenever it runs" {
  local launchers file
  launchers="$(gradle_launchers)"
  for file in "$repository_root"/.github/workflows/*.yml; do
    run unguarded_launchers "$launchers" <(yq --output-format=json '.' "$file")
    [ "$status" -eq 0 ]
    if [ -n "$output" ]; then
      echo "$(basename "$file"): $output starts Gradle without a removal of the rule that runs whenever it does"
      return 1
    fi
  done
}

@test "the launcher detection finds a run that calls Gradle and a conditional setup" {
  local launchers
  launchers="$(gradle_launchers)"
  cat >"$workspace/workflow.json" <<'JSON'
{"jobs": {
  "a": {"steps": [{"uses": "$/actions/setup", "if": "x"}, {"uses": "$/actions/gradle"}]},
  "b": {"steps": [{"run": "cd library && ./gradlew build"}]},
  "c": {"steps": [{"run": "gradle help"}]},
  "d": {"steps": [{"uses": "$/actions/setup"}, {"run": "echo gradle/verification-metadata.xml; gradlew.bat check"}]},
  "e": {"steps": [{"uses": "$/actions/local-trust"}, {"uses": "$/actions/setup", "if": "x"}, {"uses": "$/actions/gradle"}]}
}}
JSON
  run unguarded_launchers "$launchers" "$workspace/workflow.json"
  [ "$status" -eq 0 ]
  [ "$(cut -d , -f 1 <<<"$output" | paste -s -d ' ' -)" = "a b c" ]
}
