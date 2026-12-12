#!/usr/bin/env bash
# Builds the direct Mac version (Note62-macOS-Direct) as a notarized DMG plus a Sparkle appcast (docs/11-distribuce.md).
#
#   scripts/release-direct.sh [--dry-run] [--skip-notarize] [--adhoc]
#   make release-direct [RELEASE_ARGS=--dry-run]
#
#   --dry-run        print every step (secrets masked) and report missing configuration; builds and signs nothing
#   --skip-notarize  build, sign with Developer ID, make the DMG and the appcast, but do not notarize or staple
#   --adhoc          sign ad hoc (no certificate), skip notarization and the appcast: checks the build, the signing
#                    order and the DMG on a machine without credentials (the result is not for distribution)
#
# Nothing is uploaded and no tag or release is created: the files land in .build/release/ and the script prints
# what to upload. Private values (identity, notarytool profile, entitlements, provisioning profile, public key) come
# from the environment or from the git-ignored Config/Local.xcconfig, never from the repository:
#   DEVELOPER_ID_IDENTITY         Developer ID Application identity (name or hash)
#   NOTARY_PROFILE                notarytool profile stored in the Keychain
#   SPARKLE_PUBLIC_ED_KEY         EdDSA public key (`generate_keys -p`); the private key stays in the Keychain
#   SPARKLE_KEYCHAIN_ACCOUNT      Keychain account of the EdDSA key (optional; Sparkle's default is used otherwise)
#   RELEASE_ENTITLEMENTS          entitlements file kept outside the repository (optional)
#   RELEASE_PROVISIONING_PROFILE  Developer ID provisioning profile kept outside the repository (optional)
# Run it under the build lock (`n62lock make release-direct`) when several agents share the machine.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
# shellcheck source=release-lib.sh
source scripts/release-lib.sh

DRY=0 SKIP_NOTARIZE=0 ADHOC=0
for arg in "$@"; do
  case $arg in
    --dry-run) DRY=1 ;;
    --skip-notarize) SKIP_NOTARIZE=1 ;;
    --adhoc) ADHOC=1 SKIP_NOTARIZE=1 ;;
    -h | --help)
      sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "error: unknown argument: $arg (see --help)" >&2
      exit 2
      ;;
  esac
done

export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
LOCAL_XCCONFIG=Config/Local.xcconfig
OUT=.build/release
DERIVED=$OUT/derived
REPO_SLUG=note62/note62
PROBLEMS=0

# ---- configuration (values are never printed) ---------------------------------------------------------------------
SIGN_IDENTITY=$(rl_config DEVELOPER_ID_IDENTITY "$LOCAL_XCCONFIG")
NOTARY_PROFILE=$(rl_config NOTARY_PROFILE "$LOCAL_XCCONFIG")
PUBLIC_KEY=$(rl_config SPARKLE_PUBLIC_ED_KEY "$LOCAL_XCCONFIG")
KEYCHAIN_ACCOUNT=$(rl_config SPARKLE_KEYCHAIN_ACCOUNT "$LOCAL_XCCONFIG")
ENTITLEMENTS=$(rl_config RELEASE_ENTITLEMENTS "$LOCAL_XCCONFIG")
PROFILE=$(rl_config RELEASE_PROVISIONING_PROFILE "$LOCAL_XCCONFIG")
DEFAULT_ENTITLEMENTS=Apps/Note62-macOS-Direct/Note62-Direct.entitlements
((ADHOC)) && SIGN_IDENTITY=-

redact() {
  local s=$1 v
  for pair in "DEVELOPER_ID_IDENTITY:$SIGN_IDENTITY" "NOTARY_PROFILE:$NOTARY_PROFILE" "SPARKLE_PUBLIC_ED_KEY:$PUBLIC_KEY" \
    "RELEASE_ENTITLEMENTS:$ENTITLEMENTS" "RELEASE_PROVISIONING_PROFILE:$PROFILE" "SPARKLE_KEYCHAIN_ACCOUNT:$KEYCHAIN_ACCOUNT"; do
    v=${pair#*:}
    [[ -n $v && $v != "-" ]] && s=${s//"$v"/<${pair%%:*}>}
  done
  printf '%s' "$s"
}

step() { printf '\n==> %s\n' "$*"; }

# A missing configuration stops a real release with a clear message; a dry run only reports it.
problem() {
  PROBLEMS=$((PROBLEMS + 1))
  if ((DRY)); then
    echo "  [missing] $*"
  else
    echo "error: $*" >&2
    exit 1
  fi
}

run() {
  if ((DRY)); then
    echo "  [dry-run] $(redact "$(printf '%q ' "$@")")"
  else
    "$@"
  fi
}

# ---- version ------------------------------------------------------------------------------------------------------
step "Version"
DESCRIBE=$(git describe --tags --match 'v[0-9]*' --dirty --always 2>/dev/null || echo "")
if VERSION=$(rl_marketing_version "$DESCRIBE"); then
  :
elif ((DRY || ADHOC)); then
  VERSION=0.0.0
  echo "  no release tag (git describe: ${DESCRIBE:-none}); using $VERSION for this local run"
else
  problem "no release tag found. Tag the commit as vMAJOR.MINOR.PATCH (e.g. v0.1.0) first; git describe gave '${DESCRIBE:-nothing}'."
fi
if ! ((DRY || ADHOC)) && ! rl_is_release_tag "$DESCRIBE"; then
  problem "HEAD must be exactly a release tag of a clean working tree (git describe gave '$DESCRIBE')."
fi
if ! BUILD=$(rl_build_number "$(git rev-list --count HEAD 2>/dev/null || echo 0)"); then
  problem "cannot derive the build number from git rev-list --count HEAD (is this a full clone, not a shallow one?)."
fi
echo "  version $VERSION, build $BUILD (git describe: ${DESCRIBE:-none})"
TAG=v$VERSION
DMG=$OUT/Note62-$VERSION.dmg
APPCAST=$OUT/appcast.xml
DOWNLOAD_PREFIX=https://github.com/$REPO_SLUG/releases/download/$TAG/

# ---- configuration check ------------------------------------------------------------------------------------------
step "Configuration"
for tool in xcodebuild codesign hdiutil ditto plutil; do
  command -v "$tool" >/dev/null 2>&1 || problem "required tool '$tool' not found"
done
[[ -d $DEVELOPER_DIR ]] || problem "DEVELOPER_DIR '$DEVELOPER_DIR' does not exist (Xcode is expected in /Applications)."
if ((ADHOC)); then
  echo "  ad-hoc signing: no identity, no notarization, no appcast (not for distribution)"
else
  [[ -n $SIGN_IDENTITY ]] || problem "DEVELOPER_ID_IDENTITY is not set. Put the Developer ID Application identity into the environment or Config/Local.xcconfig (docs/11-distribuce.md)."
  [[ -n $PUBLIC_KEY ]] || problem "SPARKLE_PUBLIC_ED_KEY is not set: the build would have no update check. Run Sparkle's generate_keys once and put the public key into Config/Local.xcconfig."
  if ((SKIP_NOTARIZE)); then
    echo "  notarization skipped (--skip-notarize)"
  else
    [[ -n $NOTARY_PROFILE ]] || problem "NOTARY_PROFILE is not set. Create a profile with 'xcrun notarytool store-credentials' and put its name into the environment or Config/Local.xcconfig."
    xcrun --find stapler >/dev/null 2>&1 || problem "stapler not found (install Xcode command line tools)"
  fi
fi
ENTITLEMENTS_FILE=${ENTITLEMENTS:-$DEFAULT_ENTITLEMENTS}
[[ -f $ENTITLEMENTS_FILE ]] || problem "entitlements file not found (RELEASE_ENTITLEMENTS or $DEFAULT_ENTITLEMENTS)."
if [[ -n $PROFILE && ! -f $PROFILE ]]; then
  problem "RELEASE_PROVISIONING_PROFILE is set but the file does not exist."
fi
if [[ -z $PROFILE ]] && ! ((ADHOC)); then
  echo "  note: no RELEASE_PROVISIONING_PROFILE, so the build has no Keychain entitlements (docs/11-distribuce.md)"
fi
echo "  identity: $([[ -n $SIGN_IDENTITY ]] && echo set || echo missing), notary profile: $([[ -n $NOTARY_PROFILE ]] && echo set || echo missing), public key: $([[ -n $PUBLIC_KEY ]] && echo set || echo missing)"

# ---- build --------------------------------------------------------------------------------------------------------
step "Build Release"
run mkdir -p "$OUT"
[[ -d Note62.xcodeproj ]] || run xcodegen generate --spec project.yml
run xcodebuild -quiet -project Note62.xcodeproj -scheme Note62-macOS-Direct -configuration Release \
  -destination 'platform=macOS' -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO \
  "MARKETING_VERSION=$VERSION" "CURRENT_PROJECT_VERSION=$BUILD" "SPARKLE_PUBLIC_ED_KEY=$PUBLIC_KEY" build
APP=$DERIVED/Build/Products/Release/Note62.app
SPARKLE_BIN=$DERIVED/SourcePackages/artifacts/sparkle/Sparkle/bin
if ! ((DRY)); then
  [[ -d $APP ]] || problem "the build did not produce $APP"
  [[ -d $APP/Contents/Frameworks/Sparkle.framework ]] || problem "Sparkle.framework is missing in the built app"
fi

# ---- sign ---------------------------------------------------------------------------------------------------------
step "Sign (Hardened Runtime, nested code first)"
if ((ADHOC)); then TIMESTAMP=--timestamp=none; else TIMESTAMP=--timestamp; fi
SIGN_OPTS=(--force --sign "$SIGN_IDENTITY" --options runtime "$TIMESTAMP")

sign() { run codesign "${SIGN_OPTS[@]}" "$@"; }

if [[ -n $PROFILE ]]; then
  run cp "$PROFILE" "$APP/Contents/embedded.provisionprofile"
fi
FW=$APP/Contents/Frameworks/Sparkle.framework
if ((DRY)); then
  V=B
else
  V=$(basename "$(readlink "$FW/Versions/Current")")
fi
# The order from Sparkle's documentation (no --deep: the Downloader service keeps its own entitlements).
if ((DRY)) || [[ -d $FW/Versions/$V/XPCServices ]]; then
  for xpc in Installer Downloader; do
    if ((DRY)) || [[ -d $FW/Versions/$V/XPCServices/$xpc.xpc ]]; then
      if [[ $xpc == Downloader ]]; then
        sign --preserve-metadata=entitlements "$FW/Versions/$V/XPCServices/$xpc.xpc"
      else
        sign "$FW/Versions/$V/XPCServices/$xpc.xpc"
      fi
    fi
  done
fi
sign "$FW/Versions/$V/Autoupdate"
sign "$FW/Versions/$V/Updater.app"
sign "$FW"
# Any other embedded framework or helper next to Sparkle, then the app itself with its entitlements.
if ! ((DRY)) && [[ -d $APP/Contents/Frameworks ]]; then
  while IFS= read -r nested; do
    sign "$nested"
  done < <(find "$APP/Contents/Frameworks" -maxdepth 1 -mindepth 1 \( -name '*.framework' -o -name '*.dylib' \) ! -name 'Sparkle.framework')
fi
sign --entitlements "$ENTITLEMENTS_FILE" "$APP"
step "Verify signature"
run codesign --verify --deep --strict --verbose=2 "$APP"
if ! ((DRY)); then
  codesign -dvv "$APP" 2>&1 | grep -q 'flags=.*runtime' || problem "the app is not signed with Hardened Runtime"
  echo "  Hardened Runtime: yes"
fi

# ---- notarize the app ---------------------------------------------------------------------------------------------
notarize() { # file: submits it, waits, and fails unless Apple accepted it
  local file=$1 result
  if ((DRY)); then
    run xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait
    return 0
  fi
  if ! result=$(xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait 2>&1); then
    echo "$result" >&2
    echo "error: notarytool failed for $file (is the profile in NOTARY_PROFILE stored in the Keychain?)" >&2
    exit 1
  fi
  echo "$result"
  if ! grep -q 'status: Accepted' <<<"$result"; then
    echo "error: notarization of $file was not accepted. Read the log: xcrun notarytool log <submission id> --keychain-profile <NOTARY_PROFILE>" >&2
    exit 1
  fi
}

if ((SKIP_NOTARIZE)); then
  step "Notarize app: skipped"
else
  step "Notarize and staple the app"
  run ditto -c -k --keepParent "$APP" "$OUT/Note62-app.zip"
  notarize "$OUT/Note62-app.zip"
  run xcrun stapler staple "$APP"
  run xcrun stapler validate "$APP"
  run rm -f "$OUT/Note62-app.zip"
fi

# ---- DMG ----------------------------------------------------------------------------------------------------------
step "DMG"
STAGING=$OUT/dmg-staging
run rm -rf "$STAGING" "$DMG"
run mkdir -p "$STAGING"
run ditto "$APP" "$STAGING/Note62.app"
run ln -s /Applications "$STAGING/Applications"
run hdiutil create -volname Note62 -srcfolder "$STAGING" -fs HFS+ -format UDZO -ov "$DMG"
run rm -rf "$STAGING"
run codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP" "$DMG"
if ((SKIP_NOTARIZE)); then
  step "Notarize DMG: skipped"
else
  step "Notarize and staple the DMG"
  notarize "$DMG"
  run xcrun stapler staple "$DMG"
  run xcrun stapler validate "$DMG"
  run spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
fi

# ---- appcast ------------------------------------------------------------------------------------------------------
if ((ADHOC)); then
  step "Appcast: skipped (--adhoc)"
else
  step "Sign the update and generate the appcast (EdDSA key from the Keychain)"
  APPCAST_SRC=$OUT/appcast-src
  run rm -rf "$APPCAST_SRC" "$APPCAST"
  run mkdir -p "$APPCAST_SRC"
  run cp "$DMG" "$APPCAST_SRC/"
  ACCOUNT_ARGS=()
  [[ -n $KEYCHAIN_ACCOUNT ]] && ACCOUNT_ARGS=(--account "$KEYCHAIN_ACCOUNT")
  if ! ((DRY)) && [[ ! -x $SPARKLE_BIN/generate_appcast ]]; then
    problem "Sparkle's generate_appcast not found in $SPARKLE_BIN (the build did not resolve the Sparkle package?)"
  fi
  run "$SPARKLE_BIN/generate_appcast" "${ACCOUNT_ARGS[@]+"${ACCOUNT_ARGS[@]}"}" \
    --download-url-prefix "$DOWNLOAD_PREFIX" -o "$APPCAST" "$APPCAST_SRC"
  if ! ((DRY)); then
    grep -q 'sparkle:edSignature' "$APPCAST" || problem "the appcast has no EdDSA signature (is the private key in the Keychain?)"
    echo "  appcast contains an EdDSA signature"
  fi
  run rm -rf "$APPCAST_SRC"
fi

# ---- summary ------------------------------------------------------------------------------------------------------
step "Done"
if ((DRY)); then
  echo "Dry run finished: $PROBLEMS configuration problem(s) would stop a real release. Nothing was built or signed."
fi
if ((DRY || ADHOC)); then
  echo "Local run only: the result is not for publishing."
  exit 0
fi
cat <<EOF

Nothing was uploaded. To publish (as the owner), create the tag and the release and attach the files:
  git tag $TAG && git push origin $TAG
  gh release create $TAG --repo $REPO_SLUG --title "Note62 $VERSION" --notes "..." \\
    $DMG $APPCAST
The appcast must be an asset of the LATEST release: the app reads
  https://github.com/$REPO_SLUG/releases/latest/download/appcast.xml
EOF
