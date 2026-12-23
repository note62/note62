#!/usr/bin/env bash
# Archives the iOS app for a device and checks the result (docs/11-distribuce.md). Uploads nothing.
#
#   scripts/archive-ios.sh [xcodebuild setting or option]...
#   make archive-ios                                   unsigned (CODE_SIGNING_ALLOWED=NO), no account needed
#   make archive-ios SIGNING=-allowProvisioningUpdates signed with the team of Config/Local.xcconfig
#
# Version and build number come from the same place as those of the Mac release: the `vN` tag and the commit count.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
# shellcheck source=release-lib.sh
source scripts/release-lib.sh

ARCHIVE=.build/ios-archive/Note62.xcarchive

DESCRIBE=$(git describe --tags --match 'v[0-9]*' --dirty --always 2>/dev/null || echo "")
if ! VERSION=$(rl_marketing_version "$DESCRIBE"); then
  VERSION=0.0.0
  echo "archive-ios: no release tag (git describe: ${DESCRIBE:-none}); version $VERSION must not be uploaded" >&2
fi
if [[ $(git rev-parse --is-shallow-repository) == true ]]; then
  echo "archive-ios: shallow clone, the build number would be wrong (git fetch --unshallow)" >&2
  exit 1
fi
BUILD=$(rl_build_number "$(git rev-list --count HEAD)")
echo "archive-ios: version $VERSION, build $BUILD (git describe: ${DESCRIBE:-none})"

rm -rf "$ARCHIVE"
xcodebuild -project Note62.xcodeproj -scheme Note62-iOS -destination 'generic/platform=iOS' \
  -derivedDataPath .build/xcode -archivePath "$ARCHIVE" \
  "MARKETING_VERSION=$VERSION" "CURRENT_PROJECT_VERSION=$BUILD" "$@" archive

scripts/check-ios-archive.sh "$ARCHIVE/Products/Applications/Note62.app" "$VERSION" "$BUILD"
