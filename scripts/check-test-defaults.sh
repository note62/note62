#!/usr/bin/env bash
# Fails when a test creates its own `UserDefaults(suiteName:)` (#891). Such a suite leaves
# ~/Library/Preferences/<suite>.plist behind even after removePersistentDomain, and thousands of files piled up on
# development Macs. Tests take their throwaway defaults from `TestDefaults` (Packages/SharedUI/Tests/SharedUITests/
# TestDefaults.swift), which removes the file too. Runs without Xcode (also in CI).
set -euo pipefail
cd "$(dirname "$0")/.."

# Every Swift file below a Tests directory; the helper itself is the only place allowed to create a suite.
hits=$(find Apps Packages -path '*/.build' -prune -o -type f -name '*.swift' -path '*Tests*' -print0 |
  xargs -0 grep -nE 'UserDefaults\(\s*suiteName' 2>/dev/null |
  grep -v '/TestDefaults\.swift:' || true)

if [ -n "$hits" ]; then
  echo "check-test-defaults: use TestDefaults instead of UserDefaults(suiteName:) in tests:" >&2
  echo "$hits" >&2
  exit 1
fi
echo "check-test-defaults: ok"
