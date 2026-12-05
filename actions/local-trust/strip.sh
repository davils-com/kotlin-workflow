#!/usr/bin/env bash
# Removes the trust rule for local builds of Kreate from every gradle/verification-metadata.xml of
# the checkout before Gradle runs, and fails when anything that looks like it is left.
#
# A developer's machine trusts unsigned com.davils builds with the version X.Y.Z-local-SNAPSHOT,
# which kreateLocalPublish installs there. In CI no such build exists, and a remote that served one
# on a path Kreate cannot exclude would be trusted without a signature. The rule is removed by its
# exact text, which Kreate writes and checks attribute for attribute, so a variant survives the
# removal and fails the job instead of being trusted.
#
# The files stay modified in the working tree. Nothing in CI commits them, except the regeneration
# of the dependency records, which puts the committed file back before it runs Gradle.
#
# Environment: KW_CONFIG (the resolved configuration as JSON, for the working directory and the
#              verification file)

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../_lib/common.sh
source "$here/../_lib/common.sh"

# Exactly the text Kreate writes into <trusted-artifacts>, TRUST_RULE_XML of kreate-settings.
export KW_LOCAL_TRUST_RULE='<trust group="^com[.]davils($|([.].*))" version=".*-local-SNAPSHOT" regex="true" reason="Builds installed by kreateLocalPublish are unsigned and exist on this machine only. Every other com.davils artifact is verified by its signature."/>'
# The group of the rule. A trust entry that still claims it after the removal is a variant.
rule_group='^com[.]davils($|([.].*))'

config="${KW_CONFIG:-}"
if [ -z "$config" ]; then config='{}'; fi
working_directory="$(jq --raw-output '.["working-directory"] // "."' <<<"$config")"
verification_file="$(jq --raw-output '.dependencies.verification.file // ""' <<<"$config")"

# Every file Gradle may read as the metadata of a build of this checkout: the root build of the
# working directory, any other build below the checkout (an included build, a smoke project), and
# the file the configuration names.
candidates() {
  find . \( -name .git -o -name .gradle -o -name node_modules \) -prune -o \
    -path '*/gradle/verification-metadata.xml' -print
  echo "$working_directory/gradle/verification-metadata.xml"
  if [ -n "$verification_file" ]; then echo "$working_directory/$verification_file"; fi
}

files=()
while IFS= read -r file; do
  if [ -f "$file" ]; then files+=("$file"); fi
done < <(candidates | while IFS= read -r file; do
  if [ -f "$file" ]; then
    printf '%s\t%s\n' "$(cd "$(dirname "$file")" && pwd -P)/$(basename "$file")" "$file"
  fi
done | sort -u -t "$(printf '\t')" -k 1,1 | cut -f 2)

if [ "${#files[@]}" -eq 0 ]; then
  echo "No gradle/verification-metadata.xml in the checkout, so there is no trust rule to remove."
  exit 0
fi

failed=0
for file in "${files[@]}"; do
  stripped="$(mktemp)"
  # Drops every occurrence of the rule, and the line it stood on when nothing but white space (a
  # carriage return included) is left of it. ENVIRON, because -v would read backslashes as escapes.
  awk '
    BEGIN { rule = ENVIRON["KW_LOCAL_TRUST_RULE"]; removed = 0 }
    {
      line = $0
      found = 0
      while ((at = index(line, rule)) > 0) {
        line = substr(line, 1, at - 1) substr(line, at + length(rule))
        removed++
        found = 1
      }
      if (found && line ~ /^[[:space:]]*$/) next
      print line
    }
    END { print removed > "/dev/stderr" }
  ' "$file" >"$stripped" 2>"$stripped.count"
  removed="$(tr -d '\r' <"$stripped.count")"
  if [ "$removed" -gt 0 ]; then
    # Through the existing file, so that its mode and any link to it stay.
    cat "$stripped" >"$file"
    echo "Removed the trust rule for local builds $removed time(s) from $file."
  else
    echo "$file carries no trust rule for local builds."
  fi
  rm -f "$stripped" "$stripped.count"

  leftovers="$(grep --line-number --ignore-case --fixed-strings --regexp='-local-SNAPSHOT' --regexp="$rule_group" -- "$file" || true)"
  if [ -n "$leftovers" ]; then
    failed=1
    echo "::error file=$file::$file still mentions local builds after the trust rule was removed. Either a variant of the rule or stray local text is committed; CI trusts no local build, so copy the rule verbatim from the local development setup of Kreate, or remove the text."
    while IFS= read -r leftover; do
      echo "  $file:$leftover"
    done <<<"$leftovers"
  fi
done

exit "$failed"
