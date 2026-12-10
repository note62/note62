#!/bin/sh
# Builds a ~1 MB note by concatenating notes from a generated vault (Tools/gen-vault).
# Usage: Scripts/make-big-note.sh [output] [target-bytes]
set -e
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
OUT="${1:-$ROOT/Prototypes/Editor/Sample/big-note.md}"
TARGET="${2:-1048576}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" swift build -c release --package-path "$ROOT/Tools/gen-vault" >/dev/null
"$ROOT/Tools/gen-vault/.build/release/gen-vault" --count 1500 --seed 7 "$TMP/vault" >/dev/null
: > "$OUT"
find "$TMP/vault" -name '*.md' | sort | while read -r f; do
  cat "$f" >> "$OUT"
  printf '\n\n' >> "$OUT"
  if [ "$(wc -c < "$OUT")" -ge "$TARGET" ]; then break; fi
done
echo "$OUT: $(wc -c < "$OUT") bytes, $(wc -l < "$OUT") lines"
