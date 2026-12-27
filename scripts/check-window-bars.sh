#!/bin/bash
# Regression check of the bars of the main window (issues #111 and #135): synthetic clicks (CGEvent) to the top,
# middle and bottom part of every control of the note bar and of the tabs must work over their whole area, empty
# space of every bar (ribbon, sidebar header, tab row, note bar) must drag the window, and a double click there
# must zoom it. Needs a Debug build (`make build-macos`) and the permission of the terminal to post events
# (Accessibility) and to capture the screen. Run it on a desktop where the window is visible.
#
# Layout (points, from the top left corner of a 1322 pt wide window, right panel hidden): the bars are 40 pt high
# (tab row: y 0..40), the note bar under it is 34 pt high (y 40..74, centre 57). The mode switch (Editor, Side by
# Side, Preview), the only control of the note bar, is centered 91, 60 and 29 pt before the right edge.
set -euo pipefail

# This script opens the app, takes the focus and moves the pointer of whoever works on this Mac. It runs only with
# the consent of that person, given for this one run (see AGENTS.md).
if [ "${NOTE62_ALLOW_APP_LAUNCH:-}" != "yes" ]; then
    echo "error: this check opens Note62, takes the focus and clicks in it, so it did not start." >&2
    echo "Ask the person who uses this Mac first and wait for the answer. After an explicit yes, run it once with" >&2
    echo "NOTE62_ALLOW_APP_LAUNCH=yes scripts/check-window-bars.sh" >&2
    exit 2
fi

cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP=.build/xcode/Build/Products/Debug/Note62.app
TMP=$(mktemp -d)
swiftc -O scripts/ui-click.swift -o "$TMP/uiclick"

# A copy of the fixture, so that the run leaves nothing in the repository.
cp -R Fixtures/SampleVault "$TMP/vault"
open -n "$APP" --args -ApplePersistenceIgnoreState YES -N62OpenVault "$TMP/vault" -N62OpenTabs Uvod.md,README.md -N62ViewMode editor
PID=""
for _ in $(seq 1 40); do
    PID=$(pgrep -nf "$APP/Contents/MacOS/Note62" || true)
    [ -n "$PID" ] && "$TMP/uiclick" "$PID" bounds >/dev/null 2>&1 && break
    sleep 0.5
done
trap 'kill "$PID" 2>/dev/null || true; rm -rf "$TMP"' EXIT
sleep 4
# A window as big as the screen cannot be dragged: the checks run on a window of the size the layout was made for.
"$TMP/uiclick" "$PID" resize 1322 800 || true; sleep 1
click() { "$TMP/uiclick" "$PID" click "$@"; sleep 0.7; }
read -r WID WX WY WW WH < <("$TMP/uiclick" "$PID" bounds)
# A region of the window as a hash: the window is captured by its number (a screen rectangle cannot be captured
# when the display is not available to `screencapture -R`), and cropped; the picture has two pixels per point.
region() { # x y width height (points, from the top left corner of the window)
    screencapture -x -o -l"$WID" "$TMP/w.png"
    sips -c "$(($4 * 2))" "$(($3 * 2))" --cropOffset "$(($2 * 2))" "$(($1 * 2))" "$TMP/w.png" --out "$TMP/r.png" >/dev/null
    md5 -q "$TMP/r.png"
}

# The content below the bars (no hover effects in it), as a hash.
content() { region 400 140 500 300; }
EDITOR_X=$((WW - 91)); SPLIT_X=$((WW - 60)); PREVIEW_X=$((WW - 29)); BAR_Y=57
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

# Tabs: the active tab is README (the second one, around x=543); a click anywhere in the first one (x=380) switches.
click "$EDITOR_X" "$BAR_Y"; click 543 20; README=$(content)
for y in 8 20 32; do
    click 543 20; click 380 "$y"
    [ "$(content)" != "$README" ] && ok=1 || ok=0; report "Tab (y=$y)" $ok
done

# The button of the right panel (the right end of the tab row) shows the panel, and the second click hides it.
side() { region $((WW - 300)) 100 280 300; }
BEFORE=$(side)
for y in 10 20 30; do
    click $((WW - 21)) "$y"; [ "$(side)" != "$BEFORE" ] && ok=1 || ok=0; report "Right panel button (y=$y)" $ok
    click $((WW - 21)) "$y"
done
# The appearance switch in the ribbon, above the settings, changes the colors of the window. The ribbon is 40 pt
# wide and ends 8 pt above the 26 pt status bar; its buttons are 32 pt high, 2 pt apart: the settings take
# WH-66..WH-34, the appearance switch WH-100..WH-68.
LIGHT=$(content)
for y in $((WH - 95)) $((WH - 84)) $((WH - 73)); do
    click 20 "$y"; [ "$(content)" != "$LIGHT" ] && ok=1 || ok=0; report "Appearance switch (y=$y)" $ok
    click 20 "$y"
done

# Empty space of every bar: a drag moves the window, a double click zooms it and back.
for spot in "30 34 ribbon" "700 20 tab-row" "700 57 note-bar" "110 20 sidebar-header"; do
    read -r X Y NAME <<<"$spot"
    read -r _ WX WY WW _ < <("$TMP/uiclick" "$PID" bounds)
    "$TMP/uiclick" "$PID" drag "$X" "$Y" 80 50; sleep 0.8
    read -r _ NX NY _ _ < <("$TMP/uiclick" "$PID" bounds)
    if [ $((NX - WX)) -ge 60 ] && [ $((NY - WY)) -ge 30 ]; then ok=1; else ok=0; fi; report "drag: $NAME" $ok
    "$TMP/uiclick" "$PID" drag "$((X + 80))" "$((Y + 50))" -80 -50; sleep 0.8
    click "$X" "$Y" 2; sleep 1; read -r _ _ _ ZW _ < <("$TMP/uiclick" "$PID" bounds)
    if [ "$ZW" != "$WW" ]; then ok=1; else ok=0; fi; report "double click zooms: $NAME" $ok
    click "$X" "$Y" 2; sleep 1
done
exit $fail
