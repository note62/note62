#!/bin/sh
# Builds and tests the given SwiftPM packages one after another in ONE shared build folder, so a package that
# many others depend on (VaultKit, MarkdownKit...) is compiled once, not once per package. Runs them in the order
# given (scripts/packages.py list gives dependencies first) and reports every failed package at the end.
#
#   scripts/test-packages.sh Packages/VaultKit Packages/IndexKit
#   SKIP_BUILD=1 ...   only `swift test` (macOS); by default `swift build` runs first, which also compiles
#                      executables that no test depends on (Linux)
#   SCRATCH=dir        shared build folder (default .build/spm)
#
# Packages without a Tests/ folder are only built.
set -u
SCRATCH=${SCRATCH:-$PWD/.build/spm}
failed=""
for p in "$@"; do
  echo "== $p"
  if [ "${SKIP_BUILD:-}" != 1 ]; then
    swift build --package-path "$p" --scratch-path "$SCRATCH" || { failed="$failed $p"; continue; }
  fi
  if [ -d "$p/Tests" ]; then
    swift test --package-path "$p" --scratch-path "$SCRATCH" || failed="$failed $p"
  fi
done
if [ -n "$failed" ]; then
  echo "FAILED:$failed"
  exit 1
fi
