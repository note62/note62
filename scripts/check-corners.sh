#!/usr/bin/env bash
# Fails when a view or the style sheet of the preview has a radius of its own (#1649). The radii follow `corners` of the
# theme: `palette.rect(8)` or `palette.radius(8)`, in ThemeKit and EditorKit `ThemeStyle.Corners.rect`, in preview.css
# `calc(8px * var(--n62-corners, 1))`. A check box is `RoundedRectangle.checkBox`. Runs without Xcode (also in CI).
set -euo pipefail
cd "$(dirname "$0")/.."

# ThemeStyle+Corners is the scale. The other files draw what no theme changes: the icon of the app, the window itself,
# and the widgets, which the system draws outside the app.
allowed='^(Packages/ThemeKit/Sources/ThemeKit/ThemeStyle\+Corners\.swift:'
allowed+='|Apps/Note62-iOS/AppIconSection\.swift:'
allowed+='|Apps/Note62-macOS/DeskPanel\.swift:'
allowed+='|Apps/Note62-iOS-Widgets/)'

# A rounded rectangle with a number, also one behind a choice (`flag ? 5 : 8`) or a name (`AppButtonStyle.radius`), a
# corner of an uneven one, and the layer of a view. A radius from the scale (`radius(8)`) and 0 are fine.
shape='RoundedRectangle\((cornerRadius|cornerSize|cornerRadii):'
corner='(Leading|Trailing)Radius: *[0-9.]*[1-9]'
layer='\.cornerRadius = *([1-9]|0\.)'

hits=$(find Apps Packages -path '*/.build' -prune -o -path '*Tests*' -prune -o -type f -name '*.swift' -print0 |
  xargs -0 grep -nE "$shape|$corner|$layer" /dev/null |
  grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' |
  grep -vE 'cornerRadius: (chipRadius\(radius\)|look\.radius)[,)]' |
  grep -vE "$allowed" || true)

# 999px is a capsule, 50% a circle, and `em` the check box of a task.
css=$(grep -nE 'radius:' Web/src/preview.css /dev/null |
  grep -vE 'radius: (999px|50%|0|[0-9.]+em);|var\(--n62-corners, 1\)' || true)

if [ -n "$hits$css" ]; then
  echo "check-corners: take the radius from the theme (docs/14, corners), not a fixed one:" >&2
  printf '%s\n' "$hits" "$css" | sed '/^$/d' >&2
  exit 1
fi
echo "check-corners: ok"
