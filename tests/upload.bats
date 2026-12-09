#!/usr/bin/env bats

load helpers

setup() {
  setup_workspace
  staging="$workspace/staging"
  served="$workspace/served"
  mkdir -p "$staging"
  serve_release_repository
  publications='[{"path":"com/example/library-macosarm64","artifact":"library-macosarm64","task":":publishMacosArm64PublicationToDavilsRepository"},{"path":"com/example/library","artifact":"library","task":":publishKotlinMultiplatformPublicationToDavilsRepository"}]'
}

teardown() {
  stop_repository
  teardown_workspace
}

checksums() {
  md5sum "$1" | cut -d ' ' -f 1 >"$1.md5"
  sha1sum "$1" | cut -d ' ' -f 1 >"$1.sha1"
  sha256sum "$1" | cut -d ' ' -f 1 >"$1.sha256"
  sha512sum "$1" | cut -d ' ' -f 1 >"$1.sha512"
}

# stage <path> <artifact> <version> <extension>: a publication as Gradle writes it into a fresh
# directory repository, without signatures.
stage() {
  local directory="$staging/$1/$3"
  mkdir -p "$directory"
  printf '%s %s content\n' "$2" "$4" >"$directory/$2-$3.$4"
  echo '{"formatVersion":"1.1"}' >"$directory/$2-$3.module"
  echo "<project><packaging>$4</packaging></project>" >"$directory/$2-$3.pom"
  local file
  for file in "$directory"/*; do checksums "$file"; done
  cat >"$staging/$1/maven-metadata.xml" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<metadata>
  <groupId>com.example</groupId>
  <artifactId>$2</artifactId>
  <versioning>
    <latest>$3</latest>
    <release>$3</release>
    <versions>
      <version>$3</version>
    </versions>
    <lastUpdated>20261209000000</lastUpdated>
  </versioning>
</metadata>
XML
  checksums "$staging/$1/maven-metadata.xml"
}

stage_release() {
  stage com/example/library-macosarm64 library-macosarm64 "$1" klib
  stage com/example/library library "$1" jar
}

fault() {
  mkdir -p "$served/.faults"
  echo "$2" >"$served/.faults/${1//\//_}"
}

upload() {
  KW_STAGING_DIRECTORY="$staging" KW_PUBLICATIONS="$publications" KW_REPOSITORY_URL="$repository_url" \
    KW_VERSION="$1" KW_RETRIES=3 KW_BACKOFF_SECONDS=0 KW_REQUEST_TIMEOUT=10 \
    KW_MAVEN_USERNAME="${username:-deployer}" KW_MAVEN_PASSWORD="${password:-s3cret}" \
    run "$repository_root/actions/publish/upload-staged.sh"
}

klib=com/example/library-macosarm64/2.1.0/library-macosarm64-2.1.0.klib

@test "a fresh release goes up file by file and the metadata comes last" {
  stage_release 2.1.0
  upload 2.1.0
  [ "$status" -eq 0 ]
  cmp "$staging/$klib" "$served/$klib"
  cmp "$staging/com/example/library/2.1.0/library-2.1.0.pom" "$served/com/example/library/2.1.0/library-2.1.0.pom"
  grep -q '<version>2.1.0</version>' "$served/com/example/library/maven-metadata.xml"
  [ "$(cat "$served/com/example/library/maven-metadata.xml.sha256")" = "$(sha256sum "$served/com/example/library/maven-metadata.xml" | cut -d ' ' -f 1)" ]
  # Every file of every publication before any metadata, the root's metadata last.
  first_metadata="$(grep -n '^PUT .*maven-metadata.xml$' "$served/.requests" | head -n 1 | cut -d : -f 1)"
  last_file="$(grep -n '^PUT .*/2.1.0/' "$served/.requests" | tail -n 1 | cut -d : -f 1)"
  [ "$last_file" -lt "$first_metadata" ]
  [ "$(grep '^PUT .*maven-metadata.xml$' "$served/.requests" | tail -n 1)" = "PUT /com/example/library/maven-metadata.xml" ]
  # The POM of a publication after its other files.
  pom="$(grep -n '^PUT /com/example/library-macosarm64/2.1.0/library-macosarm64-2.1.0.pom$' "$served/.requests" | cut -d : -f 1)"
  module="$(grep -n '^PUT /com/example/library-macosarm64/2.1.0/library-macosarm64-2.1.0.module$' "$served/.requests" | cut -d : -f 1)"
  [ "$module" -lt "$pom" ]
  grep -q '| uploaded |' "$GITHUB_STEP_SUMMARY"
}

@test "an upload whose connection was reset after the repository stored it counts as done" {
  stage_release 2.1.0
  fault "$klib" reset
  upload 2.1.0
  [ "$status" -eq 0 ]
  cmp "$staging/$klib" "$served/$klib"
  [ "$(grep -c "^PUT /$klib\$" "$served/.requests")" = "1" ]
}

@test "a release that broke off in an earlier run is resumed" {
  stage_release 2.1.0
  mkdir -p "$(dirname "$served/$klib")"
  cp "$staging/$klib" "$served/$klib"
  upload 2.1.0
  [ "$status" -eq 0 ]
  [[ "$output" == *"unchanged  $klib"* ]]
  [ "$(grep -c "^PUT /$klib\$" "$served/.requests")" = "0" ]
  grep -q '<version>2.1.0</version>' "$served/com/example/library-macosarm64/maven-metadata.xml"
  grep -q 'resumed' "$GITHUB_STEP_SUMMARY"
}

@test "a file the repository holds with other content stops the release before anything else goes up" {
  stage_release 2.1.0
  mkdir -p "$(dirname "$served/$klib")"
  echo "another build" >"$served/$klib"
  upload 2.1.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"$klib already exists with other content"* ]]
  [[ "$output" == *"release a new version"* ]]
  [ ! -e "$served/com/example/library-macosarm64/2.1.0/library-macosarm64-2.1.0.pom" ]
  [ ! -e "$served/com/example/library-macosarm64/maven-metadata.xml" ]
}

@test "an upload that the repository stored incompletely stops the release" {
  stage_release 2.1.0
  fault "$klib" truncate
  upload 2.1.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"stored incompletely"* ]]
  [[ "$output" == *"release a new version"* ]]
}

@test "an upload that the repository cannot take for a while is tried again" {
  stage_release 2.1.0
  fault "$klib" "fail 2"
  upload 2.1.0
  [ "$status" -eq 0 ]
  [ "$(grep -c "^PUT /$klib\$" "$served/.requests")" = "3" ]
  [ "$(grep -c "^::warning::Uploading $klib failed (HTTP 503)" <<<"$output")" = "2" ]
}

@test "an upload that keeps failing stops after the retries" {
  stage_release 2.1.0
  fault "$klib" "fail 9"
  upload 2.1.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"could not be uploaded in 4 attempts: HTTP 503"* ]]
}

@test "a refused token stops the release" {
  stage_release 2.1.0
  password=wrong upload 2.1.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"::error::The repository refused $repository_url/$klib: HTTP 401."* ]]
  [ ! -e "$workspace/served/$klib" ]
}

@test "the metadata in the repository keeps its versions and lists the new one" {
  stage_release 2.1.0
  mkdir -p "$served/com/example/library"
  cat >"$served/com/example/library/maven-metadata.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<metadata>
  <groupId>com.example</groupId>
  <artifactId>library</artifactId>
  <versioning>
    <latest>2.0.0</latest>
    <release>2.0.0</release>
    <versions>
      <version>1.0.0</version>
      <version>2.0.0</version>
    </versions>
    <lastUpdated>20261207000000</lastUpdated>
  </versioning>
</metadata>
XML
  upload 2.1.0
  [ "$status" -eq 0 ]
  metadata="$served/com/example/library/maven-metadata.xml"
  grep -q '<version>1.0.0</version>' "$metadata"
  grep -q '<version>2.0.0</version>' "$metadata"
  grep -q '<version>2.1.0</version>' "$metadata"
  grep -q '<release>2.1.0</release>' "$metadata"
  grep -q '<latest>2.1.0</latest>' "$metadata"
  ! grep -q '20261207000000' "$metadata"
}

@test "metadata that already lists the version is left alone" {
  stage_release 2.1.0
  mkdir -p "$served/com/example/library"
  echo '<metadata><versioning><versions><version>2.1.0</version></versions></versioning></metadata>' >"$served/com/example/library/maven-metadata.xml"
  upload 2.1.0
  [ "$status" -eq 0 ]
  [[ "$output" == *"listed     com/example/library/maven-metadata.xml"* ]]
  [ "$(grep -c '^PUT /com/example/library/maven-metadata.xml$' "$served/.requests")" = "0" ]
}

@test "a publication the staged build left out stops the release" {
  stage com/example/library library 2.1.0 jar
  upload 2.1.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"left nothing for library-macosarm64 2.1.0"* ]]
}

# A signing key in a keyring of the test, and the signature of a file made at a given time.
signing_key() {
  export GNUPGHOME="$workspace/gnupg"
  mkdir -p "$GNUPGHOME"
  chmod 700 "$GNUPGHOME"
  gpg --batch --quiet --pinentry-mode loopback --passphrase '' --quick-gen-key 'Test <test@example.com>' ed25519 sign never 2>/dev/null
  signing_key_text="$(gpg --batch --quiet --armor --pinentry-mode loopback --passphrase '' --export-secret-keys)"
}

# sign_at <file> <signature> <seconds from now>: a signature differs with the time it was made.
sign_at() {
  rm -f "$2"
  gpg --batch --quiet --pinentry-mode loopback --passphrase '' --faked-system-time "$(($(date +%s) + $3))" \
    --armor --detach-sign --output "$2" "$1" 2>/dev/null
}

@test "a signature an earlier run left is kept when the signing key made it" {
  if ! command -v gpg >/dev/null; then skip "gpg is not installed"; fi
  signing_key
  stage_release 2.1.0
  sign_at "$staging/$klib" "$staging/$klib.asc" 200
  checksums "$staging/$klib.asc"
  mkdir -p "$(dirname "$served/$klib")"
  cp "$staging/$klib" "$served/$klib"
  sign_at "$staging/$klib" "$served/$klib.asc" 100
  sha1sum "$served/$klib.asc" | cut -d ' ' -f 1 >"$served/$klib.asc.sha1"
  ! cmp -s "$staging/$klib.asc" "$served/$klib.asc"
  KW_SIGNING_KEY="$signing_key_text" GNUPGHOME="$workspace/elsewhere" upload 2.1.0
  [ "$status" -eq 0 ]
  [[ "$output" == *"kept       $klib.asc"* ]]
  [[ "$output" == *"unchanged  $klib.asc.sha1"* ]]
  [ "$(cat "$served/$klib.asc.sha256")" = "$(sha256sum "$served/$klib.asc" | cut -d ' ' -f 1)" ]
}

@test "a signature of another key stops the release" {
  if ! command -v gpg >/dev/null; then skip "gpg is not installed"; fi
  signing_key
  stage_release 2.1.0
  sign_at "$staging/$klib" "$staging/$klib.asc" 200
  mkdir -p "$(dirname "$served/$klib")"
  cp "$staging/$klib" "$served/$klib"
  echo "-----BEGIN PGP SIGNATURE-----" >"$served/$klib.asc"
  KW_SIGNING_KEY="$signing_key_text" upload 2.1.0
  [ "$status" -eq 1 ]
  [[ "$output" == *"$klib.asc already exists with other content"* ]]
}
