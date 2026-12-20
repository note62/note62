#!/usr/bin/env python3
"""Renders the variants of the Dock icon (#927) into Apps/Note62-macOS/Assets.xcassets.

Each variant is AppIcon.icon with another color of the tile and of the motif and another motif in the middle: the
circle of the icon, a heart, or the digits 62 (the outlines of the 6 and the 2 of Brand/note62-logo.svg). The circle
and the heart are recessed like the dot of the icon (the shadows of Brand/note62-icon-dot.svg), the digits are flat.
The motif is rendered with rsvg-convert, the icon with ictool of Icon Composer (Xcode), then padded to the 824 pt tile
of a 1024 pt canvas like DockIconLight and DockIconDark. The circle of the color "followMode" is the icon itself
(DockIconLight, DockIconDark) and is not rendered here. The names must match DockIconStyle.imageName in SharedUI.

    python3 -I scripts/render-dock-icon-variants.py
"""
import json
import os
import re
import shutil
import subprocess
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CATALOG = os.path.join(ROOT, "Apps/Note62-macOS/Assets.xcassets")
ICTOOL = os.path.join(
    os.environ.get("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer"),
    "../Applications/Icon Composer.app/Contents/Executables/ictool")
ICON = json.load(open(os.path.join(ROOT, "Apps/Note62-macOS/AppIcon.icon/icon.json")))
LOGO = open(os.path.join(ROOT, "Brand/note62-logo.svg")).read()
SIX = re.search(r'<path transform="translate\(236 0\)" d="([^"]+)"', LOGO).group(1)
TWO = re.search(r'<path transform="translate\(306 0\)" d="([^"]+)"', LOGO).group(1)
HEART = ("M50,88 C20,65 2,48 2,28 C2,13 14,2 28,2 C38,2 46,8 50,16 "
         "C54,8 62,2 72,2 C86,2 98,13 98,28 C98,48 80,65 50,88 Z")
# The 6 and the 2 of the wordmark span x 236...372, y -2...102 in the units of the logo.
S62 = 4.1
T62 = f"translate({512 - 304 * S62:.2f} {512 - 50 * S62:.2f}) scale({S62})"
# motif: (suffix of the name, shapes in the 1024 pt canvas, recessed)
MOTIFS = {
    "circle": ("", ['<circle cx="512" cy="512" r="276"/>'], True),
    "heart": ("Heart", [f'<path transform="translate(199.5 236) scale(6.25)" d="{HEART}"/>'], True),
    "digits": ("62", [
        f'<path fill-rule="evenodd" clip-rule="evenodd" transform="{T62} translate(236 0)" d="{SIX}"/>',
        f'<path fill-rule="evenodd" clip-rule="evenodd" transform="{T62} translate(306 0)" d="{TWO}"/>'], False),
}
# color: (tile, tile gradient to or None, motif, shadow of the recess); "followMode" keeps the light and dark tile
# of AppIcon.icon.
COLORS = {
    "followMode": (None, None, "#1F6FEB", "#04122E"),
    "rose": ("#FFF0F3", None, "#E5486F", "#4A0718"),
    "amber": ("#1C1A17", "#2E2A24", "#F5B70A", "#3D2A00"),
    "graphite": ("#2B2D31", "#45484F", "#C9CED6", "#1A1C20"),
    "midnight": ("#0D1B3A", "#1A2E5C", "#4C8DFF", "#020817"),
    "emerald": ("#FFFFFF", None, "#1FA463", "#03301A"),
    "violet": ("#F3EEFF", "#E2D7FF", "#7C4DFF", "#1E0B55"),
}


def srgb(hex_color):
    value = hex_color.lstrip("#")
    r, g, b = (int(value[i:i + 2], 16) / 255 for i in (0, 2, 4))
    return f"srgb:{r:.5f},{g:.5f},{b:.5f},1.00000"


def motif_svg(motif, color, shadow):
    _, shapes, recessed = MOTIFS[motif]
    body = "".join(shapes)
    head = ('<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" '
            'viewBox="0 0 1024 1024" width="1024" height="1024">')
    if not recessed:
        return f'{head}<g fill="{color}">{body}</g></svg>'
    big = 'x="-512" y="-512" width="2048" height="2048"'
    mask = ('<mask id="{0}" maskUnits="userSpaceOnUse" ' + big + '><rect ' + big + ' fill="#fff"/>'
            '<use xlink:href="#shape" transform="translate({1} {1})" fill="#000"/></mask>')
    return (f'{head}<defs><g id="shape">{body}</g><clipPath id="clip">{body}</clipPath>'
            '<filter id="soft" x="-50%" y="-50%" width="200%" height="200%">'
            '<feGaussianBlur stdDeviation="27.6"/></filter>'
            + mask.format("shadow", 46.92) + mask.format("light", -28.15) +
            f'</defs><use xlink:href="#shape" fill="{color}"/><g clip-path="url(#clip)">'
            f'<g filter="url(#soft)" opacity="0.85"><rect {big} fill="{shadow}" mask="url(#shadow)"/></g>'
            f'<g filter="url(#soft)" opacity="0.45"><rect {big} fill="#FFFFFF" mask="url(#light)"/></g></g></svg>')


def image_name(color, motif, rendition):
    suffix = MOTIFS[motif][0]
    if color == "followMode":
        return "DockIcon" + suffix + ("Dark" if rendition == "Dark" else "Light")
    return "DockIcon" + color[0].upper() + color[1:] + suffix


def file_name(name):
    return re.sub(r"(?<!^)(?=[A-Z])|(?<=[a-z])(?=\d)", "-", name).lower() + ".png"


def render(work, color, motif, rendition):
    tile, gradient, fill, shadow = COLORS[color]
    icon = os.path.join(work, "AppIcon.icon")
    shutil.rmtree(icon, ignore_errors=True)
    os.makedirs(os.path.join(icon, "Assets"))
    svg = os.path.join(work, "motif.svg")
    open(svg, "w").write(motif_svg(motif, fill, shadow))
    subprocess.run(["rsvg-convert", "-w", "1024", "-h", "1024", "-o", os.path.join(icon, "Assets/dot.png"), svg],
                   check=True)
    doc = json.loads(json.dumps(ICON))
    if tile:
        doc["fill"] = {"linear-gradient": [srgb(tile), srgb(gradient)]} if gradient else {"solid": srgb(tile)}
        doc.pop("fill-specializations", None)
    json.dump(doc, open(os.path.join(icon, "icon.json"), "w"), indent=2)
    name = image_name(color, motif, rendition)
    folder = os.path.join(CATALOG, name + ".imageset")
    os.makedirs(folder, exist_ok=True)
    png = os.path.join(folder, file_name(name))
    subprocess.run([ICTOOL, icon, "--export-image", "--output-file", png, "--platform", "macOS", "--rendition",
                    rendition, "--width", "1024", "--height", "1024", "--scale", "1"], check=True,
                   stdout=subprocess.DEVNULL)
    subprocess.run(["sips", "-Z", "824", png], check=True, stdout=subprocess.DEVNULL)
    subprocess.run(["sips", "--padToHeightWidth", "1024", "1024", png], check=True, stdout=subprocess.DEVNULL)
    contents = {"images": [{"filename": os.path.basename(png), "idiom": "universal"}],
                "info": {"author": "xcode", "version": 1}}
    with open(os.path.join(folder, "Contents.json"), "w") as out:
        json.dump(contents, out, indent=2)
        out.write("\n")
    print(name)


def main():
    with tempfile.TemporaryDirectory() as work:
        for color in COLORS:
            for motif in MOTIFS:
                if color == "followMode" and motif == "circle":
                    continue
                for rendition in (["Default", "Dark"] if color == "followMode" else ["Default"]):
                    render(work, color, motif, rendition)


if __name__ == "__main__":
    main()
