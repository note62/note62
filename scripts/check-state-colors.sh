#!/usr/bin/env bash
# Fails when a view names a fixed red, orange, yellow or green for a state (#1647). An error, a warning and a success
# take their color from the theme: `.foregroundStyle(.stateDanger)`, `palette.stateColors`, in the editor
# `EditorStyle.stateColor`. Runs without Xcode (also in CI).
set -euo pipefail
cd "$(dirname "$0")/.."

# ThemeKit is where the colors are defined. The other files name a color that is no state: the choice of an accent, the
# color wheel, the badges a note asks for by name, the matches of the search in the editor, and the widgets, which use
# the colors of the app and need one for the time before its first snapshot. IndexBench has a note as a text.
allowed='^(Packages/ThemeKit/'
allowed+='|Packages/SharedUI/Sources/SharedUI/(AppearancePage|SettingsValues)\.swift'
allowed+='|Packages/EditorKit/Sources/EditorKit/Platform/(BadgeChip|EditorFind\+iOS|EditorStyle)\.swift'
allowed+='|Packages/EditorKit/Sources/EditorKit/Logic/BadgeCompletion\.swift'
allowed+='|Apps/Note62-macOS/AppearanceSettingsParts\.swift'
allowed+='|Apps/Note62-iOS-Widgets/|Packages/IndexKit/Sources/IndexBench/)'

# `Color.red`, `.red)`, `.red.opacity(`, `: .red`, `systemRed`; not `parts.red` or the `{.red}` of a note.
colors='(red|orange|yellow|green)'
pattern="(\bColor\.|(^|[^]A-Za-z0-9_)}{])\.)$colors\b|\bsystem(Red|Orange|Yellow|Green)\b"

hits=$(find Apps Packages -path '*/.build' -prune -o -path '*Tests*' -prune -o -type f -name '*.swift' -print0 |
  xargs -0 grep -nE "$pattern" 2>/dev/null |
  grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' |
  grep -vE "$allowed" || true)

if [ -n "$hits" ]; then
  echo "check-state-colors: take the color of a state from the theme (docs/14), not a fixed one:" >&2
  echo "$hits" >&2
  exit 1
fi
echo "check-state-colors: ok"
