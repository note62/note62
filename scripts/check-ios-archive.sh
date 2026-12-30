#!/usr/bin/env bash
# Checks what App Store Connect needs in a built iOS app: Info.plist, privacy manifest, icon and usage texts
# (docs/11-distribuce.md). Needs no account and no signature.
#
#   scripts/check-ios-archive.sh <Note62.app> [version build]
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

APP=${1:?usage: check-ios-archive.sh <Note62.app> [version build]}
[[ -f $APP/Info.plist ]] || {
  echo "check-ios-archive: no $APP/Info.plist" >&2
  exit 1
}

# The languages of the app, the source language first.
LANGUAGES=$(sed -n 's/^    case [A-Za-z]* = "\([A-Za-z-]*\)"$/\1/p' \
  "$(dirname "$0")/../Packages/VaultKit/Sources/VaultKit/TextLanguage.swift")

# The asset catalog of the built app, as JSON for the icon check.
ASSETS=$(xcrun assetutil --info "$APP/Assets.car")

printf '%s' "$ASSETS" | python3 -I -c '
import json, pathlib, plistlib, re, subprocess, sys

app = pathlib.Path(sys.argv[1])
languages = sys.argv[2].split()  # the first one is the source language
expected = sys.argv[3:]
problems = []


def check(condition, message):
    if not condition:
        problems.append(message)


def load(path):
    with open(path, "rb") as file:
        return plistlib.load(file)


info = load(app / "Info.plist")
check(info.get("CFBundleIdentifier") == "com.note62.app", "unexpected CFBundleIdentifier")
check(info.get("CFBundleSupportedPlatforms") == ["iPhoneOS"], "not built for a device")
check(sorted(info.get("UIDeviceFamily", [])) == [1, 2], "not for both iPhone and iPad")
version = str(info.get("CFBundleShortVersionString", ""))
build = str(info.get("CFBundleVersion", ""))
check(re.fullmatch(r"\d+(\.\d+){0,2}", version), "CFBundleShortVersionString missing or malformed")
check(re.fullmatch(r"[1-9]\d*", build), "CFBundleVersion missing or malformed")
if expected:
    check([version, build] == expected, f"version {version} ({build}), expected {expected}")
check("UILaunchScreen" in info, "no launch screen")

portrait, upside = "UIInterfaceOrientationPortrait", "UIInterfaceOrientationPortraitUpsideDown"
sides = {"UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"}
phone = set(info.get("UISupportedInterfaceOrientations~iphone", info.get("UISupportedInterfaceOrientations", [])))
pad = set(info.get("UISupportedInterfaceOrientations~ipad", []))
check(phone == sides | {portrait}, f"iPhone orientations: {sorted(phone)}")
check(pad == sides | {portrait, upside}, f"iPad orientations: {sorted(pad)}")

# Usage texts: every permission the app asks for, in every language of the app (TextLanguage.swift).
usage = [
    "NSCameraUsageDescription",
    "NSFaceIDUsageDescription",
    "NSLocalNetworkUsageDescription",
    "NSMicrophoneUsageDescription",
    "NSSpeechRecognitionUsageDescription",
]
for key in usage:
    check(str(info.get(key, "")).strip(), f"{key} is missing")
check(len(languages) > 1, "cannot read the languages of the app")
for language in languages[1:]:
    texts_path = app / f"{language}.lproj" / "InfoPlist.strings"
    texts = load(texts_path) if texts_path.is_file() else {}
    for key in usage:
        check(str(texts.get(key, "")).strip(), f"{key} has no text in {language}")

# Privacy manifest of the app (the reasons of docs/11).
reasons = {
    "NSPrivacyAccessedAPICategoryFileTimestamp": ["3B52.1", "C617.1", "DDA9.1"],
    "NSPrivacyAccessedAPICategorySystemBootTime": ["35F9.1"],
    "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1"],
}
manifest_path = app / "PrivacyInfo.xcprivacy"
if manifest_path.is_file():
    manifest = load(manifest_path)
    check(manifest.get("NSPrivacyTracking") is False, "NSPrivacyTracking must be false")
    check(manifest.get("NSPrivacyTrackingDomains") == [], "no tracking domains expected")
    check(manifest.get("NSPrivacyCollectedDataTypes") == [], "no collected data expected")
    declared = {
        item.get("NSPrivacyAccessedAPIType"): sorted(item.get("NSPrivacyAccessedAPITypeReasons", []))
        for item in manifest.get("NSPrivacyAccessedAPITypes", [])
    }
    check(declared == reasons, f"required-reason APIs differ: {declared}")
else:
    problems.append("no PrivacyInfo.xcprivacy in the app")

# Third-party packages with their own manifest: it must have reached the app.
for bundle in ["GRDB_GRDB", "ZIPFoundation_ZIPFoundation", "swift-crypto_Crypto"]:
    check(any((app / f"{bundle}.bundle").rglob("PrivacyInfo.xcprivacy")), f"{bundle}: no privacy manifest")

# The Share extension goes with the app: the same version and build, and its own privacy manifest.
share = app / "PlugIns" / "Note62 Share.appex"
if (share / "Info.plist").is_file():
    extension = load(share / "Info.plist")
    check(extension.get("CFBundleIdentifier") == "com.note62.app.share", "unexpected identifier of the Share extension")
    check([str(extension.get("CFBundleShortVersionString")), str(extension.get("CFBundleVersion"))] == [version, build],
          "the version of the Share extension differs from the app")
    check((share / "PrivacyInfo.xcprivacy").is_file(), "no privacy manifest in the Share extension")
else:
    problems.append("no Share extension in the app")

# The widgets go with the app, too.
widgets = app / "PlugIns" / "Note62 Widgets.appex"
if (widgets / "Info.plist").is_file():
    extension = load(widgets / "Info.plist")
    check(extension.get("CFBundleIdentifier") == "com.note62.app.widgets", "unexpected identifier of the widgets")
    check([str(extension.get("CFBundleShortVersionString")), str(extension.get("CFBundleVersion"))] == [version, build],
          "the version of the widgets differs from the app")
    check((widgets / "PrivacyInfo.xcprivacy").is_file(), "no privacy manifest in the widgets")
else:
    problems.append("no widgets in the app")

# Required-reason APIs that nothing declares must not appear among the imported symbols.
symbols = subprocess.run(
    ["xcrun", "nm", "-u", str(app / "Note62")], capture_output=True, text=True, check=True
).stdout.split()
forbidden = {
    "_statfs",
    "_statvfs",
    "_fstatfs",
    "_fstatvfs",
    "_NSFileSystemFreeSize",
    "_NSFileSystemSize",
    "_NSURLVolumeAvailableCapacityKey",
    "_NSURLVolumeAvailableCapacityForImportantUsageKey",
    "_NSURLVolumeTotalCapacityKey",
}
found = sorted(forbidden.intersection(symbols))
check(not found, f"disk space APIs without a declared reason: {found}")

# Icon.
check(info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {}).get("CFBundleIconName") == "AppIcon",
      "CFBundleIconName is not AppIcon")
icon = [e for e in json.load(sys.stdin) if isinstance(e, dict) and e.get("Name") == "AppIcon"]
large = [e for e in icon if e.get("PixelWidth") == 1024 and e.get("PixelHeight") == 1024]
check(large, "no 1024x1024 app icon in Assets.car")
check(all(e.get("Opaque", True) for e in large), "the 1024x1024 app icon has transparency")

if problems:
    sys.exit("\n".join("check-ios-archive: " + p for p in problems))
print(f"check-ios-archive: {app.name} {version} ({build}) ok")
' "$APP" "$LANGUAGES" "${@:2}"
