#!/usr/bin/env bash
# Checks that a built Mac app carries the appearance-aware app icon (issue #695): the compiled catalog
# (Contents/Resources/Assets.car) must hold an AppIcon icon stack (made by actool from AppIcon.icon) with the dark
# variant (NSAppearanceNameDarkAqua) and the light one (NSAppearanceNameAqua), and Info.plist must name it
# (CFBundleIconName). Without it the Dock shows only the fallback icon and ignores the system appearance.
#
#   scripts/check-app-icon.sh [path/to/Note62.app]     (default: the Debug build of `make build-macos`)
#   make check-app-icon [APP=path/to/Note62.app]
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP=${1:-.build/xcode/Build/Products/Debug/Note62.app}
CAR=$APP/Contents/Resources/Assets.car
PLIST=$APP/Contents/Info.plist

fail() {
  echo "check-app-icon: $*" >&2
  exit 1
}

[[ -f $CAR ]] || fail "no $CAR (build the app first)"
NAME=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconName' "$PLIST" 2>/dev/null || true)
[[ $NAME == AppIcon ]] || fail "CFBundleIconName in $PLIST is '${NAME:-missing}', expected AppIcon"

xcrun assetutil --info "$CAR" | python3 -I -c '
import json, sys

entries = [e for e in json.load(sys.stdin) if isinstance(e, dict)]
icon = [e for e in entries if e.get("Name", "").split("/")[0] == "AppIcon"]
types = {e.get("AssetType") for e in icon}
appearances = {e.get("Appearance") for e in icon if e.get("Appearance")}
problems = []
if "IconImageStack" not in types:
    problems.append("no AppIcon icon stack (actool made only a flat fallback set; is AppIcon.icon in the target?)")
for needed in ("NSAppearanceNameAqua", "NSAppearanceNameDarkAqua"):
    if needed not in appearances:
        problems.append("AppIcon has no variant " + needed)
if problems:
    sys.exit("check-app-icon: " + "; ".join(problems))
print("AppIcon OK: " + ", ".join(sorted(types - {None})) + "; variants " + ", ".join(sorted(appearances)))
' || exit 1
