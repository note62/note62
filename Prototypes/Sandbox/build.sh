#!/bin/bash
# Builds two ad-hoc signed bundles: build/SandboxProbe-sandbox.app and build/SandboxProbe-nosandbox.app,
# plus build/ext/ with the fake agent signed three ways (for the "outside the bundle" tests).
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$(dirname "$0")"
B=build
rm -rf "$B"
mkdir -p "$B/ext"

swiftc -O Agent/main.swift Shared/Checks.swift -o "$B/agent-unsigned"
swiftc -O App/main.swift Shared/Checks.swift -framework AppKit -o "$B/probe-unsigned"

sign_agent() { # <output> <entitlements|->
  cp "$B/agent-unsigned" "$1"
  if [ "$2" = "-" ]; then codesign --force --sign - "$1"; else codesign --force --sign - --entitlements "$2" "$1"; fi
}
for dir in "$B/ext"; do
  sign_agent "$dir/n62-agent-plain" -
  sign_agent "$dir/n62-agent-inherit" Entitlements/helper-inherit.entitlements
done

# Optional: the real claude binary re-signed ad hoc with sandbox+inherit (copy only, nothing is installed).
if [ -x "$HOME/.local/bin/claude" ]; then
  cp -L "$HOME/.local/bin/claude" "$B/ext/claude-inherit"
  codesign --force --sign - --entitlements Entitlements/helper-inherit.entitlements "$B/ext/claude-inherit"
fi

make_app() { # <name> <bundle id> <app entitlements|->
  local app="$B/$1.app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
  sed "s/__BUNDLE_ID__/$2/" Info.plist > "$app/Contents/Info.plist"
  cp "$B/probe-unsigned" "$app/Contents/MacOS/SandboxProbe"
  cp -R Localization/cs.lproj Localization/en.lproj "$app/Contents/Resources/"
  cp Agent/agent.js "$app/Contents/Resources/agent.js"
  chmod +x "$app/Contents/Resources/agent.js"
  sign_agent "$app/Contents/Helpers/n62-agent-inherit" Entitlements/helper-inherit.entitlements
  sign_agent "$app/Contents/Helpers/n62-agent-plain" -
  sign_agent "$app/Contents/Helpers/n62-agent-sandbox-only" Entitlements/helper-sandbox-only.entitlements
  if [ "$3" = "-" ]; then codesign --force --sign - "$app"; else codesign --force --sign - --entitlements "$3" "$app"; fi
  codesign --verify --strict "$app" && echo "built $app"
}
make_app SandboxProbe-sandbox com.note62.proto.sandbox.on Entitlements/sandbox.entitlements
make_app SandboxProbe-nosandbox com.note62.proto.sandbox.off -
make_app SandboxProbe-sandbox-tempexc com.note62.proto.sandbox.tempexc Entitlements/sandbox-temp-exceptions.entitlements
