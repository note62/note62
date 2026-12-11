#!/bin/bash
# Regression check of the bars of the main window (issues #111 and #135): synthetic clicks (CGEvent) to the top,
# middle and bottom part of every control of the note bar and of the tabs must work over their whole area, empty
# space of every bar (ribbon, sidebar header, tab row, note bar) must drag the window, and a double click there
# must zoom it. Needs a Debug build (`make build-macos`) and the permission of the terminal to post events
# (Accessibility) and to capture the screen. Run it on a desktop where the window is visible.
#
# Layout (points, from the top left corner of a 1322 pt wide window, right panel hidden): the bars are 40 pt high
# (tab row: y 0..40), the note bar under it is 34 pt high (y 40..74, centre 57). The mode switch (Editor, Side by
# Side, Preview) is centered 160, 129 and 98 pt before the right edge.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP=.build/xcode/Build/Products/Debug/Note62.app
TMP=$(mktemp -d)
swiftc -O scripts/ui-click.swift -o "$TMP/uiclick"

open -n "$APP" --args -N62OpenVault "$PWD/Fixtures/SampleVault" -N62OpenTabs Uvod.md,README.md -N62ViewMode editor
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

# The content below the bars (no hover effects in it), as a hash.
content() { screencapture -x -R"$((WX + 400)),$((WY + 140)),500,300" "$TMP/c.png"; md5 -q "$TMP/c.png"; }
EDITOR_X=$((WW - 160)); SPLIT_X=$((WW - 129)); PREVIEW_X=$((WW - 98)); BAR_Y=57
click "$EDITOR_X" "$BAR_Y"; EDITOR=$(content)
click "$PREVIEW_X" "$BAR_Y"; PREVIEW=$(content)
click "$SPLIT_X" "$BAR_Y"; SPLIT=$(content)

fail=0
report() { if [ "$2" = 1 ]; then echo "ok    $1"; else echo "FAIL  $1"; fail=1; fi; }
# Mode switch: from another mode, a click in the top, middle and bottom of the segment must switch to its mode.
for y in 47 52 57 62 67; do
    click "$PREVIEW_X" "$BAR_Y"; click "$EDITOR_X" "$y"
    [ "$(content)" = "$EDITOR" ] && ok=1 || ok=0; report "Editor (y=$y)" $ok
    click "$EDITOR_X" "$BAR_Y"; click "$PREVIEW_X" "$y"
    [ "$(content)" = "$PREVIEW" ] && ok=1 || ok=0; report "Preview (y=$y)" $ok
    click "$EDITOR_X" "$BAR_Y"; click "$SPLIT_X" "$y"
    [ "$(content)" = "$SPLIT" ] && ok=1 || ok=0; report "Side by Side (y=$y)" $ok
done

# Tabs: the active tab is README (the second one, around x=427); a click anywhere in the first one (x=345) switches.
click "$EDITOR_X" "$BAR_Y"; click 427 20; README=$(content)
for y in 8 20 32; do
    click 427 20; click 345 "$y"
    [ "$(content)" != "$README" ] && ok=1 || ok=0; report "Tab (y=$y)" $ok
done

# Empty space of every bar: a drag moves the window, a double click zooms it and back.
for spot in "700 20 tab-row" "700 57 note-bar" "110 20 sidebar-header" "30 20 ribbon"; do
    read -r X Y NAME <<<"$spot"
    read -r _ WX WY WW _ < <("$TMP/uiclick" "$PID" bounds)
    "$TMP/uiclick" "$PID" drag "$X" "$Y" 80 50; sleep 0.8
    read -r _ NX NY _ _ < <("$TMP/uiclick" "$PID" bounds)
    if [ $((NX - WX)) -ge 60 ] && [ $((NY - WY)) -ge 30 ]; then ok=1; else ok=0; fi; report "drag: $NAME" $ok
    "$TMP/uiclick" "$PID" drag "$((X + 80))" "$((Y + 50))" -80 -50; sleep 0.8
    click "$X" "$Y" 2; sleep 1; read -r _ _ _ ZW _ < <("$TMP/uiclick" "$PID" bounds)
    if [ "$ZW" -gt "$WW" ]; then ok=1; else ok=0; fi; report "double click zooms: $NAME" $ok
    click "$X" "$Y" 2; sleep 1
done
exit $fail
