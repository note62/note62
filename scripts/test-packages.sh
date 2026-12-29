#!/bin/sh
# Builds and tests the given SwiftPM packages one after another in ONE shared build folder, so a package that
# many others depend on (VaultKit, MarkdownKit...) is compiled once, not once per package. Runs them in the order
# given (scripts/packages.py list gives dependencies first) and reports every failed package at the end.
#
#   scripts/test-packages.sh Packages/VaultKit Packages/IndexKit
#   SKIP_BUILD=1 ...   only `swift test` (macOS); by default `swift build` runs first, which also compiles
#                      executables that no test depends on (Linux)
#   COMPILE_ONLY=1     no tests are run: `swift build --build-tests`, so the test code is compiled too
#   SCRATCH=dir        shared build folder (default .build/spm)
#   NO_PARALLEL="A B"  packages (by folder name) whose tests run one at a time (`swift test --no-parallel`): the
#                      suites that drive WebKit or the main actor compete for a slow machine and then fail on
#                      time they only miss because of the others, not because of a fault
#   PACKAGE_TIMEOUT=N  seconds one package may take (build and tests); a package over it is stopped and reported
#                      as failed, so a hung test costs minutes and names the package, not the whole job
#
# Packages without a Tests/ folder are only built.
set -u
SCRATCH=${SCRATCH:-$PWD/.build/spm}
failed=""

# descendants PID: prints every process below PID, children before their own children.
descendants() {
  for child in $(pgrep -P "$1" 2>/dev/null); do
    echo "$child"
    descendants "$child"
  done
}

# run_limited COMMAND...: runs the command, and stops it (and everything it started) when PACKAGE_TIMEOUT seconds
# pass. The processes to stop are collected before the first signal: once the command itself is gone, what it
# started belongs to another parent and cannot be found through it any more.
run_limited() {
  if [ "${PACKAGE_TIMEOUT:-0}" -le 0 ]; then
    "$@"
    return $?
  fi
  timeout_flag="${TMPDIR:-/tmp}/test-packages.$$.timeout"
  rm -f "$timeout_flag"
  "$@" &
  command_pid=$!
  (
    waited=0
    while [ "$waited" -lt "$PACKAGE_TIMEOUT" ]; do
      sleep 1
      kill -0 "$command_pid" 2>/dev/null || exit 0
      waited=$((waited + 1))
    done
    : >"$timeout_flag"
    echo "TIMEOUT: stopping after ${PACKAGE_TIMEOUT} s: $*" >&2
    stopped="$command_pid $(descendants "$command_pid")"
    kill -TERM $stopped 2>/dev/null
    sleep 5
    kill -KILL $stopped 2>/dev/null
  ) &
  guard_pid=$!
  wait "$command_pid"
  status=$?
  if [ -e "$timeout_flag" ]; then
    # The guard is stopping the command: let it finish, or what survived the first signal would stay running.
    wait "$guard_pid" 2>/dev/null
    rm -f "$timeout_flag"
    [ "$status" -eq 0 ] && status=124
  else
    kill "$guard_pid" 2>/dev/null
    wait "$guard_pid" 2>/dev/null
  fi
  return $status
}

for p in "$@"; do
  echo "== $p"
  if [ "${COMPILE_ONLY:-}" = 1 ]; then
    run_limited swift build --build-tests --package-path "$p" --scratch-path "$SCRATCH" || failed="$failed $p"
    continue
  fi
  if [ "${SKIP_BUILD:-}" != 1 ]; then
    run_limited swift build --package-path "$p" --scratch-path "$SCRATCH" || { failed="$failed $p"; continue; }
  fi
  if [ -d "$p/Tests" ]; then
    mode=""
    for name in ${NO_PARALLEL:-}; do
      [ "$(basename "$p")" = "$name" ] && mode="--no-parallel"
    done
    run_limited swift test --package-path "$p" --scratch-path "$SCRATCH" $mode || failed="$failed $p"
  fi
done
if [ -n "$failed" ]; then
  echo "FAILED:$failed"
  exit 1
fi
