#!/usr/bin/env bash
# Gives the install script of Trivy an unzip on Windows. That script unpacks the zip of the
# Windows release with unzip, which the runner image windows-2025-vs2026 no longer ships with Git
# Bash since its version 20261207. The tar of Windows (bsdtar) reads zip archives and is part of
# the system since Windows Server 2019, so a stand-in named unzip hands the archive to it. Where
# an unzip is there, nothing changes.
#
# Environment:
#   KW_DIRECTORY  a directory of its own for the stand-in
#   KW_TAR        the tar that reads zip archives; the one of Windows by default
#   GITHUB_PATH, SYSTEMROOT

set -euo pipefail

if command -v unzip >/dev/null 2>&1; then
  echo "unzip is there."
  exit 0
fi

to_unix() {
  if command -v cygpath >/dev/null 2>&1; then cygpath --unix "$1"; else printf '%s\n' "$1"; fi
}

to_windows() {
  if command -v cygpath >/dev/null 2>&1; then cygpath --windows "$1"; else printf '%s\n' "$1"; fi
}

tar_exe="${KW_TAR:-$(to_unix "${SYSTEMROOT:-C:\\Windows}")/System32/tar.exe}"
if [ ! -x "$tar_exe" ]; then
  echo "::error::Neither unzip nor the tar of Windows ($tar_exe) is there to unpack Trivy."
  exit 1
fi

directory="$(to_unix "${KW_DIRECTORY:?}")"
mkdir -p "$directory"
{
  echo '#!/usr/bin/env bash'
  echo '# unzip <archive> unpacks into the current directory, all the install script of Trivy asks of it.'
  printf 'tar_exe=%q\n' "$tar_exe"
  cat <<'SCRIPT'
exec "$tar_exe" -xf "$1"
SCRIPT
} >"$directory/unzip"
chmod +x "$directory/unzip"
to_windows "$directory" >>"${GITHUB_PATH:?}"
echo "unzip is missing; $tar_exe stands in for it."
