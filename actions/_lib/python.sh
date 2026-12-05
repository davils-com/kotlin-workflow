#!/usr/bin/env bash
# Finds a Python 3.8 or newer and sets the array python_command to run it isolated (-I): no
# PYTHON* variables, no user site, nothing imported from the current directory.
#
# python3 first. On a Windows runner python3 may be the stub of the Microsoft Store, which fails
# the version check and gives way to python and to the launcher py.

find_python() {
  local candidate
  local launcher=()
  for candidate in python3 python py; do
    if ! command -v "$candidate" >/dev/null 2>&1; then continue; fi
    launcher=()
    if [ "$candidate" = py ]; then launcher=(-3); fi
    if "$candidate" ${launcher[@]+"${launcher[@]}"} -I -c 'import sys; sys.exit(0 if sys.version_info >= (3, 8) else 1)' >/dev/null 2>&1; then
      # Read by the script that sources this file.
      # shellcheck disable=SC2034
      python_command=("$candidate" ${launcher[@]+"${launcher[@]}"} -I)
      return 0
    fi
  done
  echo "::error::No Python 3.8 or newer on this runner: python3, python and py are missing or older." >&2
  return 1
}
