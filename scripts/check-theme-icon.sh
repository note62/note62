#!/bin/bash
# Verifies that a built Note62.app has the theme file icon (#951): ThemeDocument.icns in Resources and the keys
# CFBundleTypeIconFile (theme document type) and UTTypeIconFile (exported type com.note62.theme-package) pointing to it.
# Usage: scripts/check-theme-icon.sh <path/to/Note62.app>
set -euo pipefail
app=${1:?usage: check-theme-icon.sh <Note62.app>}
plist="$app/Contents/Info.plist"
icns="$app/Contents/Resources/ThemeDocument.icns"
[ -s "$icns" ] || { echo "missing $icns" >&2; exit 1; }
# the file must be a valid icon set
[ "$(head -c 4 "$icns")" = "icns" ] || { echo "$icns is not an icns file" >&2; exit 1; }
fail=0
for i in 0 1 2 3; do
  types=$(plutil -extract "CFBundleDocumentTypes.$i.LSItemContentTypes" json -o - "$plist" 2>/dev/null || true)
  case "$types" in *com.note62.theme-package*)
    v=$(plutil -extract "CFBundleDocumentTypes.$i.CFBundleTypeIconFile" raw -o - "$plist" 2>/dev/null || true)
    [ "$v" = "ThemeDocument" ] && found_doc=1 ;;
  esac
  id=$(plutil -extract "UTExportedTypeDeclarations.$i.UTTypeIdentifier" raw -o - "$plist" 2>/dev/null || true)
  if [ "$id" = "com.note62.theme-package" ]; then
    v=$(plutil -extract "UTExportedTypeDeclarations.$i.UTTypeIconFile" raw -o - "$plist" 2>/dev/null || true)
    [ "$v" = "ThemeDocument" ] && found_ut=1
  fi
done
[ "${found_doc:-0}" = 1 ] || { echo "CFBundleTypeIconFile of the theme document type is not ThemeDocument" >&2; fail=1; }
[ "${found_ut:-0}" = 1 ] || { echo "UTTypeIconFile of com.note62.theme-package is not ThemeDocument" >&2; fail=1; }
[ $fail = 0 ] && echo "ok: $icns ($(wc -c < "$icns" | tr -d ' ') bytes), both Info.plist keys point to it"
exit $fail
