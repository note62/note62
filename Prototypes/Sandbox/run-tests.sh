#!/bin/bash
# Runs the probe in both variants and stores reports in results/.
# Needs a built tree (./build.sh). Temporarily copies two fake agents to ~/.local/bin
# (removed on exit) and creates a throw-away vault in $VAULT.
set -uo pipefail
cd "$(dirname "$0")"
ROOT="$PWD"
VAULT="${VAULT:-${TMPDIR:-/tmp}/n62-sandbox-vault}"
HOME_FILE="$HOME/.gitconfig"
OUT="$ROOT/results"
mkdir -p "$OUT" "$VAULT" "$HOME/.local/bin"
rm -f "$OUT"/*.txt "$OUT"/*.err
echo "# note in the vault" > "$VAULT/note.md"

cleanup() {
  rm -f "$HOME/.local/bin/n62-agent-plain" "$HOME/.local/bin/n62-agent-inherit" "$HOME"/n62-sandbox-probe-*.tmp
  rm -rf "$HOME"/Library/"Application Scripts"/com.note62.proto.sandbox.*
}
trap cleanup EXIT
cp build/ext/n62-agent-plain build/ext/n62-agent-inherit "$HOME/.local/bin/"

run_variant() { # <name> <bundle id>
  local name="$1" id="$2" app="$ROOT/build/SandboxProbe-$1.app"
  local support="$HOME/Library/Containers/$id/Data/Library/Application Support/$id"
  [ "$name" = nosandbox ] && support="$HOME/Library/Application Support/$id"
  rm -f "$VAULT"/written-by-*.md
  mkdir -p "$HOME/Library/Application Scripts/$id"
  # the user-visible step: the app asks for the scripts folder (here: opened through LaunchServices) and installs the wrapper
  echo "== $name: install wrapper into Application Scripts"
  open -W -a "$app" --stdout "$OUT/install-$name.txt" --stderr "$OUT/install-$name.err" "$HOME/Library/Application Scripts/$id" --args --install-script
  cat "$OUT/install-$name.txt"; sleep 2
  rm -rf "$HOME/Library/Containers/$id" "$HOME/Library/Application Support/$id"
  local start; start="$(date '+%Y-%m-%d %H:%M:%S')"

  echo "== $name: grant (folder opened through LaunchServices)"
  open -W -a "$app" --stdout "$OUT/grant-$name.txt" --stderr "$OUT/grant-$name.err" "$VAULT"
  cat "$OUT/grant-$name.txt"

  echo "== $name: probe (launched through LaunchServices)"
  sleep 2
  open -W -a "$app" --stdout "$OUT/probe-$name.txt" --stderr "$OUT/probe-$name.err" --args \
    --probe --home-file "$HOME_FILE" --ext-dir "$ROOT/build/ext" --ext-dir "$HOME/.local/bin"
  [ -s "$OUT/probe-$name.err" ] || rm -f "$OUT/probe-$name.err"
  echo "report: $OUT/probe-$name.txt"

  /usr/bin/log show --start "$start" --style compact \
    --predicate 'sender == "Sandbox" OR (process == "sandboxd") OR (eventMessage CONTAINS "Sandbox:" AND eventMessage CONTAINS "deny")' \
    > "build/sandbox-log-$name.raw" 2>&1
  # keep only denials of the probe and its children (the raw log also holds other apps)
  grep -E "Sandbox: (SandboxProbe|n62-agent[a-z-]*|env|zsh|node|claude|claude-inherit|curl|ls)\\([0-9]+\\) deny" "build/sandbox-log-$name.raw" | cut -c1-220 > "$OUT/sandbox-log-$name.txt"
  echo "sandbox denials of the probe: $(grep -c . "$OUT/sandbox-log-$name.txt")"
  ls "$VAULT"
}

run_variant sandbox com.note62.proto.sandbox.on
run_variant sandbox-tempexc com.note62.proto.sandbox.tempexc
run_variant nosandbox com.note62.proto.sandbox.off
find "$OUT" -name "*.err" -size 0 -delete
rm -f "$VAULT"/written-by-*.md

# Make the stored reports shareable: no user name, no full PATH, no machine-specific paths.
for f in "$OUT"/*.txt "$OUT"/*.err; do
  [ -f "$f" ] || continue
  sed -i "" \
    -e "s#$ROOT#<Prototypes/Sandbox>#g" -e "s#$VAULT#<vault>#g" -e "s#$HOME#~#g" \
    -e "s#^PATH: .*#PATH: (omitted)#" -e "s#stdout: PATH=.*#stdout: PATH=(omitted)#" "$f"
done
