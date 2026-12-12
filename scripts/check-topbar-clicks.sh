#!/bin/bash
# Regression check of the top bar of the main window (issue #111): synthetic clicks (CGEvent) to the top and bottom
# part of every view mode button must switch the mode, empty space of the bar must drag the window and a double
# click there must zoom it. Needs a Debug build (`make build-macos`) and the permission of the terminal to post
# events (Accessibility) and to capture the screen. Run it on a desktop where the window is visible.
#
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP=.build/xcode/Build/Products/Debug/Note62.app
TMP=$(mktemp -d)
swiftc -O scripts/ui-click.swift -o "$TMP/uiclick"

open -n "$APP" --args -N62OpenVault "$PWD/Fixtures/SampleVault" -N62OpenNote Uvod.md
PID=""
for _ in $(seq 1 40); do
    PID=$(pgrep -nf "$APP/Contents/MacOS/Note62" || true)
    [ -n "$PID" ] && "$TMP/uiclick" "$PID" bounds >/dev/null 2>&1 && break
    sleep 0.5
done
trap 'kill "$PID" 2>/dev/null || true; rm -rf "$TMP"' EXIT
sleep 4
click() { "$TMP/uiclick" "$PID" click "$@"; sleep 0.7; }
read -r _ WX WY WW WH < <("$TMP/uiclick" "$PID" bounds)

# The content below the top bar (no hover effects in it), as a hash.
content() { screencapture -x -R"$((WX + 600)),$((WY + 120)),500,300" "$TMP/c.png"; md5 -q "$TMP/c.png"; }
# The buttons are centered 26 pt from the top; x measured from the left edge of a 1322 pt wide window.
EDITOR_X=$((WW - 422)); PREVIEW_X=$((WW - 356)); SPLIT_X=$((WW - 271))
click "$PREVIEW_X" 26; PREVIEW=$(content)
click "$SPLIT_X" 26; SPLIT=$(content)

fail=0
check() { # name x y expected-hash-or-"not <hash>"
    if [ "$4" = "not" ]; then
        click "$2" 26; click "$PREVIEW_X" 26 # make sure we start from the preview
        click "$2" "$3"
        [ "$(content)" != "$PREVIEW" ] && ok=1 || ok=0
    else
        click "$EDITOR_X" 26
        click "$2" "$3"
        [ "$(content)" = "$4" ] && ok=1 || ok=0
    fi
    if [ $ok = 1 ]; then echo "ok    $1 (y=$3)"; else echo "FAIL  $1 (y=$3)"; fail=1; fi
}
for y in 14 20 26 32 38; do
    check Preview "$PREVIEW_X" "$y" "$PREVIEW"
    check "Side by Side" "$SPLIT_X" "$y" "$SPLIT"
    check Editor "$EDITOR_X" "$y" not
done

# Empty space of the bar: a drag moves the window, a double click zooms it and back.
"$TMP/uiclick" "$PID" drag 420 26 80 50; sleep 0.8
read -r _ NX NY _ _ < <("$TMP/uiclick" "$PID" bounds)
if [ $((NX - WX)) -ge 60 ] && [ $((NY - WY)) -ge 30 ]; then echo "ok    drag"; else echo "FAIL  drag"; fail=1; fi
click 420 26 2; sleep 1; read -r _ _ _ ZW _ < <("$TMP/uiclick" "$PID" bounds)
if [ "$ZW" -gt "$WW" ]; then echo "ok    double click zooms"; else echo "FAIL  double click zooms"; fail=1; fi
exit $fail
