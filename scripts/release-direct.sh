#!/usr/bin/env bash
# Builds the direct Mac version (Note62-macOS-Direct) as a notarized DMG plus a Sparkle appcast (docs/11-distribuce.md).
#
#   scripts/release-direct.sh [--dry-run] [--skip-notarize] [--adhoc] [--allow-no-keychain] [--legacy-feed]
#   make release-direct [RELEASE_ARGS=--dry-run]
#
#   --dry-run        print every step (secrets masked) and report missing configuration; builds and signs nothing
#   --skip-notarize  local run: build, sign with Developer ID and make the DMG, but no notarization, no staple and no
#                    appcast (the result is not for distribution)
#   --adhoc          local run: sign ad hoc (no certificate), no notarization, no appcast: checks the build, the
#                    signing order and the DMG on a machine without credentials
#   --allow-no-keychain  allow a real release without RELEASE_ENTITLEMENTS and RELEASE_PROVISIONING_PROFILE; the app
#                    then cannot use the data protection Keychain (API keys, MCP token and lock key cannot be saved)
#   --legacy-feed   transition: also print the commands that publish the same release and appcast to the original repo
#                   (LEGACY_REPO_SLUG), whose appcast older installations still read (docs/11-distribuce.md)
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
#   NOTE62_APP_GROUP              App Group of the Share extension, with the team prefix (optional; empty = sharing is off)
#   RELEASE_SHARE_PROVISIONING_PROFILE  Developer ID provisioning profile of the Share extension (optional)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
# shellcheck source=release-lib.sh
source scripts/release-lib.sh

DRY=0 SKIP_NOTARIZE=0 ADHOC=0 ALLOW_NO_KEYCHAIN=0 LEGACY_FEED=0
for arg in "$@"; do
  case $arg in
    --dry-run) DRY=1 ;;
    --skip-notarize) SKIP_NOTARIZE=1 ;;
    --adhoc) ADHOC=1 SKIP_NOTARIZE=1 ;;
    --allow-no-keychain) ALLOW_NO_KEYCHAIN=1 ;;
    --legacy-feed) LEGACY_FEED=1 ;;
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
# The single place that names the repositories. Releases (DMG + appcast) live in REPO_SLUG, which has no source code;
# SUFeedURL in Apps/Note62-macOS-Direct/Info.plist must point to the same repository. LEGACY_REPO_SLUG is the source
# repository whose appcast the first test installations still read (transition, see --legacy-feed).
REPO_SLUG=note62/releases
LEGACY_REPO_SLUG=note62/note62
PROBLEMS=0

# ---- configuration (values are never printed) ---------------------------------------------------------------------
SIGN_IDENTITY=$(rl_config DEVELOPER_ID_IDENTITY "$LOCAL_XCCONFIG")
NOTARY_PROFILE=$(rl_config NOTARY_PROFILE "$LOCAL_XCCONFIG")
PUBLIC_KEY=$(rl_config SPARKLE_PUBLIC_ED_KEY "$LOCAL_XCCONFIG")
KEYCHAIN_ACCOUNT=$(rl_config SPARKLE_KEYCHAIN_ACCOUNT "$LOCAL_XCCONFIG")
ENTITLEMENTS=$(rl_config RELEASE_ENTITLEMENTS "$LOCAL_XCCONFIG")
PROFILE=$(rl_config RELEASE_PROVISIONING_PROFILE "$LOCAL_XCCONFIG")
APP_GROUP=$(rl_config NOTE62_APP_GROUP "$LOCAL_XCCONFIG")
SHARE_PROFILE=$(rl_config RELEASE_SHARE_PROVISIONING_PROFILE "$LOCAL_XCCONFIG")
DEFAULT_ENTITLEMENTS=Apps/Note62-macOS-Direct/Note62-Direct.entitlements
((ADHOC)) && SIGN_IDENTITY=-

# Local runs never produce anything to publish: no notarization, no appcast, no publishing instructions.
LOCAL=0
((ADHOC || SKIP_NOTARIZE)) && LOCAL=1
rl_add_secret DEVELOPER_ID_IDENTITY "$SIGN_IDENTITY"
rl_add_secret NOTARY_PROFILE "$NOTARY_PROFILE"
rl_add_secret SPARKLE_PUBLIC_ED_KEY "$PUBLIC_KEY"
rl_add_secret SPARKLE_KEYCHAIN_ACCOUNT "$KEYCHAIN_ACCOUNT"
rl_add_secret RELEASE_ENTITLEMENTS "$ENTITLEMENTS"
rl_add_secret RELEASE_PROVISIONING_PROFILE "$PROFILE"
rl_add_secret NOTE62_APP_GROUP "$APP_GROUP"
rl_add_secret RELEASE_SHARE_PROVISIONING_PROFILE "$SHARE_PROFILE"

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
    echo "  [dry-run] $(rl_redact_command "$@")"
  else
    "$@"
  fi
}

# ---- version ------------------------------------------------------------------------------------------------------
step "Version"
DESCRIBE=$(git describe --tags --match 'v[0-9]*' --dirty --always 2>/dev/null || echo "")
if VERSION=$(rl_marketing_version "$DESCRIBE"); then
  :
elif ((DRY || LOCAL)); then
  VERSION=0.0.0
  echo "  no release tag (git describe: ${DESCRIBE:-none}); using $VERSION for this local run"
else
  problem "no release tag found. Tag the commit as vMAJOR.MINOR.PATCH (e.g. v0.1.0) first; git describe gave '${DESCRIBE:-nothing}'."
fi
if ! ((DRY || LOCAL)) && ! rl_is_release_tag "$DESCRIBE"; then
  problem "HEAD must be exactly a release tag of a clean working tree (git describe gave '$DESCRIBE')."
fi
if [[ $(git rev-parse --is-shallow-repository 2>/dev/null) == true ]]; then
  problem "this is a shallow clone, so the commit count (build number) would be wrong. Run: git fetch --unshallow"
fi
if ! ((DRY || LOCAL)) && [[ -n $(git status --porcelain 2>/dev/null) ]]; then
  problem "the working tree is not clean (changes or untracked files). Commit or remove them first."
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
for tool in xcodebuild xcodegen codesign hdiutil ditto plutil; do
  command -v "$tool" >/dev/null 2>&1 || problem "required tool '$tool' not found"
done
[[ -d $DEVELOPER_DIR ]] || problem "DEVELOPER_DIR '$DEVELOPER_DIR' does not exist (Xcode is expected in /Applications)."
if ((ADHOC)); then
  echo "  ad-hoc signing: no identity, no notarization, no appcast (not for distribution)"
else
  [[ -n $SIGN_IDENTITY ]] || problem "DEVELOPER_ID_IDENTITY is not set. Put the Developer ID Application identity into the environment or Config/Local.xcconfig (docs/11-distribuce.md)."
  if [[ -z $PUBLIC_KEY ]]; then
    problem "SPARKLE_PUBLIC_ED_KEY is not set: the build would have no update check. Run Sparkle's generate_keys once and put the public key into Config/Local.xcconfig."
  elif ! rl_valid_public_key "$PUBLIC_KEY"; then
    problem "SPARKLE_PUBLIC_ED_KEY is not a valid EdDSA public key (44 base64 characters = 32 bytes). In an xcconfig file a '//' starts a comment: write every '//' of the key as '/\$()/' (docs/11-distribuce.md)."
  fi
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
if [[ -f $ENTITLEMENTS_FILE ]] && rl_entitlements_need_profile "$ENTITLEMENTS_FILE" && [[ -z $PROFILE ]]; then
  problem "the entitlements ask for keychain-access-groups but RELEASE_PROVISIONING_PROFILE is not set: the signed app would not launch."
fi
if ! ((LOCAL)) && [[ -z $ENTITLEMENTS || -z $PROFILE ]]; then
  if ((ALLOW_NO_KEYCHAIN)); then
    echo "  warning: --allow-no-keychain: no Keychain entitlements, the app cannot save API keys, the MCP token or the lock key"
  else
    problem "a release needs RELEASE_ENTITLEMENTS and RELEASE_PROVISIONING_PROFILE (the app uses the data protection Keychain). Pass --allow-no-keychain to release without them anyway."
  fi
fi
echo "  identity: $([[ -n $SIGN_IDENTITY ]] && echo set || echo missing), notary profile: $([[ -n $NOTARY_PROFILE ]] && echo set || echo missing), public key: $([[ -n $PUBLIC_KEY ]] && echo set || echo missing)"

# ---- build --------------------------------------------------------------------------------------------------------
step "Build Release"
run mkdir -p "$OUT"
run scripts/build-libgit2.sh  # static libgit2 for GitKit (gitignored, so a fresh checkout has none)
run xcodegen generate --spec project.yml
run xcodebuild -quiet -project Note62.xcodeproj -scheme Note62-macOS-Direct -configuration Release \
  -destination 'platform=macOS' -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO \
  "MARKETING_VERSION=$VERSION" "CURRENT_PROJECT_VERSION=$BUILD" "SPARKLE_PUBLIC_ED_KEY=$PUBLIC_KEY" "NOTE62_APP_GROUP=$APP_GROUP" build
APP=$DERIVED/Build/Products/Release/Note62.app
SPARKLE_BIN=$DERIVED/SourcePackages/artifacts/sparkle/Sparkle/bin
if ! ((DRY)); then
  [[ -d $APP ]] || problem "the build did not produce $APP"
  [[ -d $APP/Contents/Frameworks/Sparkle.framework ]] || problem "Sparkle.framework is missing in the built app"
  scripts/check-app-icon.sh "$APP" || problem "the built app has no appearance-aware icon (light and dark variant)"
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
# The bridge of the MCP server (docs/08) is nested code too: signed on its own before the app, without entitlements.
BRIDGE=$APP/Contents/MacOS/note62-mcp-bridge
if ! ((DRY)) && [[ ! -x $BRIDGE ]]; then problem "note62-mcp-bridge is missing in the built app"; fi
sign "$BRIDGE"
# The Share extension (docs/10, docs/11) is nested code, too: sandboxed, with the App Group of the app. codesign takes
# the entitlements literally, so the variable of the repository file is replaced by NOTE62_APP_GROUP here. Without a
# group the extension still loads, but its window says that sharing is not set up.
SHARE=$APP/Contents/PlugIns/Note62\ Share.appex
if ! ((DRY)) && [[ ! -d $SHARE ]]; then problem "the Share extension is missing in the built app"; fi
SHARE_ENTITLEMENTS=$(mktemp -t note62-share)
if [[ -n $APP_GROUP ]]; then
  sed "s|\$(NOTE62_APP_GROUP)|$APP_GROUP|" Apps/Note62-ShareExtension/Note62-Share.entitlements >"$SHARE_ENTITLEMENTS"
else
  echo "  warning: NOTE62_APP_GROUP is not set: the Share extension is signed without an App Group, sharing is off"
  sed '/application-groups/,/<\/array>/d' Apps/Note62-ShareExtension/Note62-Share.entitlements >"$SHARE_ENTITLEMENTS"
fi
if [[ -n $SHARE_PROFILE ]]; then
  [[ -f $SHARE_PROFILE ]] || problem "RELEASE_SHARE_PROVISIONING_PROFILE is set but the file does not exist."
  run cp "$SHARE_PROFILE" "$SHARE/Contents/embedded.provisionprofile"
fi
sign --entitlements "$SHARE_ENTITLEMENTS" "$SHARE"
rm -f "$SHARE_ENTITLEMENTS"
# The Dock tile plug-in (#934, docs/09) is nested code, too: signed on its own before the app, without entitlements
# (the Dock loads it; it only reads the preferences of the app).
DOCK_TILE=$APP/Contents/PlugIns/Note62DockTile.docktileplugin
if ! ((DRY)) && [[ ! -d $DOCK_TILE ]]; then problem "the Dock tile plug-in is missing in the built app"; fi
sign "$DOCK_TILE"
sign --entitlements "$ENTITLEMENTS_FILE" "$APP"
step "Verify signature"
run codesign --verify --deep --strict --verbose=2 "$APP"
if ! ((DRY)); then
  SIGNATURE_INFO=$(codesign -dvv "$APP" 2>&1)
  grep -q 'flags=.*runtime' <<<"$SIGNATURE_INFO" || problem "the app is not signed with Hardened Runtime"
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
if ((LOCAL)); then
  step "Appcast: skipped (local run)"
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
    grep -q 'sparkle:edSignature' "$APPCAST" || problem "the appcast has no EdDSA signature of the update (is the private key in the Keychain?)"
    grep -q '<!-- sparkle-signatures:' "$APPCAST" || problem "the appcast itself is not signed (the app requires a signed feed, SURequireSignedFeed)"
    echo "  the update and the appcast are signed (EdDSA)"
  fi
  run rm -rf "$APPCAST_SRC"
fi

# ---- summary ------------------------------------------------------------------------------------------------------
step "Done"
if ((DRY)); then
  echo "Dry run finished: $PROBLEMS configuration problem(s) would stop a real release. Nothing was built or signed."
fi
if ((DRY || LOCAL)); then
  echo "Local run only: the result is not for publishing."
  exit 0
fi
cat <<EOF

Nothing was uploaded. The tag $TAG exists locally. To publish (as the owner), push the tag of the source and create
the release in $REPO_SLUG (it holds no source, so its own tag is created on its main branch) with the files:
  git push origin $TAG
  gh release create $TAG --repo $REPO_SLUG --target main --title "Note62 $VERSION" --notes "..." \\
    $DMG $APPCAST
The appcast must be an asset of the LATEST release: the app reads
  https://github.com/$REPO_SLUG/releases/latest/download/appcast.xml
EOF
if ((LEGACY_FEED)); then
  cat <<EOF

Transition (--legacy-feed): older installations still read the appcast in $LEGACY_REPO_SLUG. Publish the same release
there too, so that their update leads to this version (its appcast points to the DMG in $REPO_SLUG):
  gh release create $TAG --repo $LEGACY_REPO_SLUG --title "Note62 $VERSION" --notes "..." \\
    $DMG $APPCAST
Keep that release as the latest one of $LEGACY_REPO_SLUG until every test installation has updated.
EOF
fi
