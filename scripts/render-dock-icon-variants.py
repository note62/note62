#!/usr/bin/env python3
"""Renders the variants of the Dock icon (#927) into Apps/Note62-macOS/Assets.xcassets.

Each variant is AppIcon.icon with another color of the tile and of the motif and another motif in the middle: the
circle of the icon, a heart, or the digits 62 (the outlines of the 6 and the 2 of Brand/note62-logo.svg). The circle
and the heart are recessed like the dot of the icon (the shadows of Brand/note62-icon-dot.svg), the digits are flat.
The motif is rendered with rsvg-convert, the icon with ictool of Icon Composer (Xcode), then padded to the 824 pt tile
of the canvas, at 512 px (the Dock draws the icon at most 256 pt, 512 px on Retina; a larger image only makes the app
bigger), and compressed losslessly (zlib level 9, the best of the PNG row filters; no extra tool needed). The circle of
the color "followMode" is the icon itself (DockIconLight, DockIconDark of #695, scaled to 512 px with the same
compression: `--shrink-icon`) and is not rendered here. The names must match
DockIconStyle.imageName in SharedUI.

    python3 -I scripts/render-dock-icon-variants.py                 (the variants)
    python3 -I scripts/render-dock-icon-variants.py --shrink-icon   (DockIconLight, DockIconDark to 512 px)
"""
import json
import os
import re
import shutil
import subprocess
import sys
import struct
import tempfile
import zlib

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
# The size of the images and of the tile in them (824 of 1024 pt, like the system draws the icon).
SIZE = 512
TILE = 412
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


def paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    return a if pa <= pb and pa <= pc else (b if pb <= pc else c)


def unfilter(raw, width, bpp):
    stride = width * bpp
    rows, prev, pos = [], bytes(stride), 0
    while pos < len(raw):
        kind, line = raw[pos], bytearray(raw[pos + 1:pos + 1 + stride])
        pos += 1 + stride
        for i in range(stride):
            left = line[i - bpp] if i >= bpp else 0
            if kind == 1:
                line[i] = (line[i] + left) & 255
            elif kind == 2:
                line[i] = (line[i] + prev[i]) & 255
            elif kind == 3:
                line[i] = (line[i] + ((left + prev[i]) >> 1)) & 255
            elif kind == 4:
                line[i] = (line[i] + paeth(left, prev[i], prev[i - bpp] if i >= bpp else 0)) & 255
        rows.append(bytes(line))
        prev = line
    return rows


def filtered(line, prev, kind, bpp):
    if kind == 0:
        return line
    out = bytearray(len(line))
    for i, value in enumerate(line):
        left = line[i - bpp] if i >= bpp else 0
        if kind == 1:
            out[i] = (value - left) & 255
        elif kind == 2:
            out[i] = (value - prev[i]) & 255
        elif kind == 3:
            out[i] = (value - ((left + prev[i]) >> 1)) & 255
        else:
            out[i] = (value - paeth(left, prev[i], prev[i - bpp] if i >= bpp else 0)) & 255
    return bytes(out)


def optimize_png(path):
    """Rewrites an 8-bit PNG losslessly smaller: the same pixels and color chunks, no metadata, each row with the
    filter that suits it best, the best of a few zlib strategies."""
    data = open(path, "rb").read()
    chunks, pos = [], 8
    while pos < len(data):
        length, kind = struct.unpack(">I4s", data[pos:pos + 8])
        chunks.append((kind, data[pos + 8:pos + 8 + length]))
        pos += 12 + length
    header = dict(chunks)[b"IHDR"]
    width, _, depth, color_type, _, _, interlace = struct.unpack(">IIBBBBB", header)
    if depth != 8 or interlace or color_type not in (2, 6):
        return
    bpp = 4 if color_type == 6 else 3
    rows = unfilter(zlib.decompress(b"".join(body for kind, body in chunks if kind == b"IDAT")), width, bpp)
    candidates, prev = {kind: bytearray() for kind in range(6)}, bytes(width * bpp)
    for line in rows:
        options = [filtered(line, prev, kind, bpp) for kind in range(5)]
        for kind in range(5):
            candidates[kind] += bytes([kind]) + options[kind]
        # Adaptive: the filter with the smallest sum of the bytes as signed values.
        best = min(range(5), key=lambda kind: sum(v if v < 128 else 256 - v for v in options[kind]))
        candidates[5] += bytes([best]) + options[best]
        prev = line
    best_idat = None
    for raw in candidates.values():
        for strategy in (zlib.Z_DEFAULT_STRATEGY, zlib.Z_FILTERED):
            packer = zlib.compressobj(9, zlib.DEFLATED, 15, 9, strategy)
            packed = packer.compress(bytes(raw)) + packer.flush()
            if best_idat is None or len(packed) < len(best_idat):
                best_idat = packed
    keep = [(kind, body) for kind, body in chunks if kind in (b"IHDR", b"PLTE", b"sRGB", b"iCCP", b"gAMA", b"cHRM")]
    out = bytearray(data[:8])
    for kind, body in keep + [(b"IDAT", best_idat), (b"IEND", b"")]:
        out += struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body) & 0xFFFFFFFF)
    if len(out) < len(data):
        open(path, "wb").write(out)


def render(work, color, motif, rendition):
    tile, gradient, fill, shadow = COLORS[color]
    icon = os.path.join(work, "AppIcon.icon")
    shutil.rmtree(icon, ignore_errors=True)
    os.makedirs(os.path.join(icon, "Assets"))
    svg = os.path.join(work, "motif.svg")
    open(svg, "w").write(motif_svg(motif, fill, shadow))
    subprocess.run(["rsvg-convert", "-w", "1024", "-h", "1024", "-o", os.path.join(icon, "Assets/dot.png"),
                    svg], check=True)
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
    subprocess.run(["sips", "-Z", str(TILE), png], check=True, stdout=subprocess.DEVNULL)
    subprocess.run(["sips", "--padToHeightWidth", str(SIZE), str(SIZE), png], check=True, stdout=subprocess.DEVNULL)
    optimize_png(png)
    contents = {"images": [{"filename": os.path.basename(png), "idiom": "universal"}],
                "info": {"author": "xcode", "version": 1}}
    with open(os.path.join(folder, "Contents.json"), "w") as out:
        json.dump(contents, out, indent=2)
        out.write("\n")
    print(name)


def shrink(png):
    """Scales an image of the catalog rendered larger (the icon of #695 was 1024 px) to the size of the variants."""
    subprocess.run(["sips", "-Z", str(SIZE), png], check=True, stdout=subprocess.DEVNULL)
    optimize_png(png)


def main():
    if sys.argv[1:2] == ["--shrink-icon"]:
        for name in ("DockIconLight", "DockIconDark"):
            shrink(os.path.join(CATALOG, name + ".imageset", file_name(name)))
        return
    with tempfile.TemporaryDirectory() as work:
        for color in COLORS:
            for motif in MOTIFS:
                if color == "followMode" and motif == "circle":
                    continue
                for rendition in (["Default", "Dark"] if color == "followMode" else ["Default"]):
                    render(work, color, motif, rendition)


if __name__ == "__main__":
    main()
