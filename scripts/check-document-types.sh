#!/usr/bin/env bash
# Checks which Info.plist declares document types (#827): a development build (Debug of Note62-macOS) must not, so it
# stays out of Finder's "Open With"; the Release plist and the direct build's one must, or opening files from Finder
# (#781) stops working in the installed app.
#
#   scripts/check-document-types.sh            checks the source plists (no Xcode needed; runs in CI)
#   scripts/check-document-types.sh <Note62.app> [yes|no]   checks a built app (default: no, as for Debug)
set -euo pipefail
cd "$(dirname "$0")/.."

fail() {
  echo "check-document-types: $*" >&2
  exit 1
}

# No python3 here: the Linux CI image lacks it. Source plists are XML; a built one may be binary (plutil, macOS only).
has_types() {
  if command -v plutil >/dev/null 2>&1; then
    plutil -extract CFBundleDocumentTypes raw -o /dev/null "$1" >/dev/null 2>&1
  else
    grep -q '<key>CFBundleDocumentTypes</key>' "$1"
  fi
}

expect() { # <plist> <yes|no>
  [[ -f $1 ]] || fail "no $1"
  if has_types "$1"; then
    [[ $2 == yes ]] || fail "$1 declares CFBundleDocumentTypes, a development build must not"
  else
    [[ $2 == no ]] || fail "$1 has no CFBundleDocumentTypes, the installed app must open files from Finder"
  fi
}

if [[ $# -ge 1 ]]; then
  expect "$1/Contents/Info.plist" "${2:-no}"
  echo "check-document-types: $1 ok"
  exit 0
fi

expect Config/Note62-macOS-Info-Debug.plist no
expect Config/Note62-macOS-Info.plist yes
expect Apps/Note62-macOS-Direct/Info.plist yes
grep -q '^ *INFOPLIST_FILE: Config/Note62-macOS-Info-Debug.plist' project.yml ||
  fail "project.yml does not use the Debug plist for the Debug configuration"
echo "check-document-types: ok"
