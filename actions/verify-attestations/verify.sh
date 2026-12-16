#!/usr/bin/env bash
# Verifies that every artifact in KW_DIRECTORY, every JAR, klib, AAR and WAR, carries an
# attestation of KW_PREDICATE_TYPE that KW_SIGNER signed for KW_REPOSITORY.
#
# One attestation names every artifact that a release run attested, so asking the API about each
# artifact in turn is wasted: it took a release of a hundred artifacts more than six minutes per
# predicate type. This script downloads the bundles of the first artifact and the trusted root of
# Sigstore once, then verifies every artifact against them offline. An artifact that the pooled
# bundles do not name, such as one that an earlier run of an interrupted release attested, adds
# its own bundles to the pool. When its bundles or the trusted root cannot be downloaded, the
# artifact is verified online, as `gh attestation verify` does by default. Offline verification
# checks the same as online verification: the signature against the trusted root, the signer and
# the source repository in the certificate, the predicate type and the digest of the artifact.
#
# Every artifact is verified, and the step fails after the last one if any of them failed.
#
# Environment: KW_DIRECTORY, KW_REPOSITORY (owner/name), KW_SIGNER (owner/name),
#              KW_PREDICATE_TYPE, GH_TOKEN

set -euo pipefail

directory="${KW_DIRECTORY:?KW_DIRECTORY is not set}"
repository="${KW_REPOSITORY:?KW_REPOSITORY is not set}"
signer="${KW_SIGNER:?KW_SIGNER is not set}"
predicate_type="${KW_PREDICATE_TYPE:?KW_PREDICATE_TYPE is not set}"

directory="$(cd "$directory" && pwd)"
pool="$(mktemp -d)"
trap 'rm -rf "$pool"' EXIT
mkdir -p "$pool/downloads"
bundles="$pool/bundles.jsonl"
root="$pool/trusted-root.jsonl"

# Without the trusted root every artifact is verified online.
offline=true
if ! gh attestation trusted-root >"$root" || [ ! -s "$root" ]; then
  echo "::warning::The trusted root of Sigstore could not be downloaded; every artifact is verified online."
  offline=false
fi

verify_offline() {
  gh attestation verify "$1" --repo "$repository" --signer-repo "$signer" \
    --predicate-type "$predicate_type" --bundle "$bundles" --custom-trusted-root "$root"
}

# The bundles of every attestation of the predicate type that names the artifact.
pool_bundles_of() {
  (cd "$pool/downloads" && gh attestation download "$1" --repo "$repository" --predicate-type "$predicate_type" >/dev/null) || return 1
  cat "$pool"/downloads/*.jsonl >"$bundles"
}

verify_online() {
  gh attestation verify "$1" --repo "$repository" --signer-repo "$signer" --predicate-type "$predicate_type"
}

verified=0
online=0
failed=0
for artifact in "$directory"/*.jar "$directory"/*.klib "$directory"/*.aar "$directory"/*.war; do
  if [ ! -e "$artifact" ]; then continue; fi
  name="$(basename "$artifact")"

  if [ "$offline" = "true" ]; then
    # A miss here only means that the pool lacks the bundles of the artifact.
    if [ -s "$bundles" ] && verify_offline "$artifact" >/dev/null 2>&1; then
      verified=$((verified + 1))
      continue
    fi
    if pool_bundles_of "$artifact"; then
      if verify_offline "$artifact"; then
        verified=$((verified + 1))
        continue
      fi
      echo "::error::$name carries no attestation of $predicate_type that $signer signed for $repository."
      failed=$((failed + 1))
      continue
    fi
  fi

  if verify_online "$artifact"; then
    verified=$((verified + 1))
    online=$((online + 1))
  else
    echo "::error::$name carries no attestation of $predicate_type that $signer signed for $repository."
    failed=$((failed + 1))
  fi
done

echo "Verified $verified artifact(s) against $predicate_type, $online of them online."
if [ "$failed" -gt 0 ]; then
  echo "::error::$failed artifact(s) failed the verification of $predicate_type."
  exit 1
fi
