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
    python3 -I scripts/render-dock-icon-variants.py --ios           (the icons of the iPhone and iPad app)
    python3 -I scripts/render-dock-icon-variants.py --playful       (the playful icons of both apps)

The icons of iOS (#1314) are the same colors and motifs in Apps/Note62-iOS/Assets.xcassets: square and opaque 1024 px
images without the tile and the margin of the Mac, because iOS masks the icon itself, rendered with rsvg-convert alone.
Each style has an app icon set (AppIcon...) and a small image for its card in Settings (IconPreview...). The color
"followMode" has a light, a dark and a tinted image; the other colors look the same in every appearance. The light
image of the default icon (AppIcon.appiconset/icon-1024.png) is kept as it is. The names must match
DockIconStyle.appIconSetName and iconPreviewName in SharedUI.

The playful icons (#1715, #1721) are pictures, not a color and a motif. The sources are in Brand/playful-icons (1024 px, sRGB,
square, opaque). From each the script makes the image for the Dock (the picture is a layer over the whole tile of
AppIcon.icon, so the margin and the corners are the ones of the other variants), the app icon set of iOS and the small
image for its card. The set has every size iOS shows instead of one image of 1024 px: Xcode stores that one twice (for
the iPhone and the iPad) and such a picture would take 2 MB. The metadata of all files are removed.
"""
import concurrent.futures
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


def optimize_png(path, opaque=False):
    """Rewrites an 8-bit PNG losslessly smaller: the same pixels and color chunks, no metadata, each row with the
    filter that suits it best, the best of a few zlib strategies. `opaque` drops an alpha channel that is all 255."""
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
    dropped = opaque and bpp == 4 and all(line[3::4].count(255) == width for line in rows)
    if dropped:
        rows = [bytes(v for i, v in enumerate(line) if i % 4 != 3) for line in rows]
        bpp = 3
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
    if dropped:
        # The color type of the header: RGB without alpha.
        keep = [(kind, body[:9] + bytes([2]) + body[10:] if kind == b"IHDR" else body) for kind, body in keep]
    out = bytearray(data[:8])
    for kind, body in keep + [(b"IDAT", best_idat), (b"IEND", b"")]:
        out += struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body) & 0xFFFFFFFF)
    if len(out) < len(data) or dropped:
        open(path, "wb").write(out)


def export_dock_icon(work, doc, layer, name, rendition):
    """Renders AppIcon.icon with the document `doc` and the image `layer` instead of the dot into the image set."""
    icon = os.path.join(work, "AppIcon.icon")
    shutil.rmtree(icon, ignore_errors=True)
    os.makedirs(os.path.join(icon, "Assets"))
    shutil.copyfile(layer, os.path.join(icon, "Assets/dot.png"))
    with open(os.path.join(icon, "icon.json"), "w") as out:
        json.dump(doc, out, indent=2)
    folder = os.path.join(CATALOG, name + ".imageset")
    os.makedirs(folder, exist_ok=True)
    png = os.path.join(folder, file_name(name))
    subprocess.run([ICTOOL, icon, "--export-image", "--output-file", png, "--platform", "macOS", "--rendition",
                    rendition, "--width", "1024", "--height", "1024", "--scale", "1"], check=True,
                   stdout=subprocess.DEVNULL)
    subprocess.run(["sips", "-Z", str(TILE), png], check=True, stdout=subprocess.DEVNULL)
    subprocess.run(["sips", "--padToHeightWidth", str(SIZE), str(SIZE), png], check=True, stdout=subprocess.DEVNULL)
    optimize_png(png)
    write_set(folder, [{"filename": os.path.basename(png), "idiom": "universal"}])


def render(work, color, motif, rendition):
    tile, gradient, fill, shadow = COLORS[color]
    svg = os.path.join(work, "motif.svg")
    with open(svg, "w") as out:
        out.write(motif_svg(motif, fill, shadow))
    layer = os.path.join(work, "motif.png")
    subprocess.run(["rsvg-convert", "-w", "1024", "-h", "1024", "-o", layer, svg], check=True)
    doc = json.loads(json.dumps(ICON))
    if tile:
        doc["fill"] = {"linear-gradient": [srgb(tile), srgb(gradient)]} if gradient else {"solid": srgb(tile)}
        doc.pop("fill-specializations", None)
    name = image_name(color, motif, rendition)
    export_dock_icon(work, doc, layer, name, rendition)
    print(name)


def shrink(png):
    """Scales an image of the catalog rendered larger (the icon of #695 was 1024 px) to the size of the variants."""
    subprocess.run(["sips", "-Z", str(SIZE), png], check=True, stdout=subprocess.DEVNULL)
    optimize_png(png)


IOS_CATALOG = os.path.join(ROOT, "Apps/Note62-iOS/Assets.xcassets")
PREVIEW = 180
# The looks of "followMode" on iOS: the tiles of AppIcon.icon in light and dark, and the gray image the system tints.
IOS_FOLLOW = {
    "light": ("#FFFFFF", None, "#1F6FEB", "#04122E"),
    "dark": ("#161618", None, "#1F6FEB", "#04122E"),
    "tinted": ("#000000", None, "#D0D0D0", "#000000"),
}


def ios_svg(motif, tile, gradient, fill, shadow):
    """The motif on a full square of the tile color."""
    svg = motif_svg(motif, fill, shadow)
    start = svg.index(">") + 1
    paint, defs = tile, ""
    if gradient:
        paint = "url(#tile)"
        defs = ('<defs><linearGradient id="tile" x1="0" y1="0" x2="0" y2="1">'
                f'<stop offset="0" stop-color="{tile}"/><stop offset="1" stop-color="{gradient}"/>'
                '</linearGradient></defs>')
    return f'{svg[:start]}{defs}<rect width="1024" height="1024" fill="{paint}"/>{svg[start:]}'


def ios_image(work, svg, png, size):
    source = os.path.join(work, "icon.svg")
    open(source, "w").write(svg)
    subprocess.run(["rsvg-convert", "-w", str(size), "-h", str(size), "-o", png, source], check=True)
    optimize_png(png, opaque=True)


def write_set(folder, images):
    with open(os.path.join(folder, "Contents.json"), "w") as out:
        json.dump({"images": images, "info": {"author": "xcode", "version": 1}}, out, indent=2)
        out.write("\n")


def appearance_entry(appearance):
    return {} if appearance == "light" else {"appearances": [{"appearance": "luminosity", "value": appearance}]}


def render_ios(work, color, motif):
    name = ("" if color == "followMode" else color[0].upper() + color[1:]) + MOTIFS[motif][0]
    looks = IOS_FOLLOW if color == "followMode" else {"light": COLORS[color]}
    icon_set = os.path.join(IOS_CATALOG, f"AppIcon{name}.appiconset")
    preview_set = os.path.join(IOS_CATALOG, f"IconPreview{name}.imageset")
    os.makedirs(icon_set, exist_ok=True)
    os.makedirs(preview_set, exist_ok=True)
    icons, previews = [], []
    for appearance, look in looks.items():
        tail = "" if appearance == "light" else "-" + appearance
        svg = ios_svg(motif, *look)
        icon = f"icon-1024{tail}.png"
        if not (color == "followMode" and motif == "circle" and appearance == "light"):
            ios_image(work, svg, os.path.join(icon_set, icon), 1024)
        icons.append({**appearance_entry(appearance), "filename": icon, "idiom": "universal", "platform": "ios",
                      "size": "1024x1024"})
        if appearance != "tinted":
            preview = f"preview{tail}.png"
            ios_image(work, svg, os.path.join(preview_set, preview), PREVIEW)
            previews.append({**appearance_entry(appearance), "filename": preview, "idiom": "universal"})
    write_set(icon_set, icons)
    write_set(preview_set, previews)
    print("AppIcon" + name)


# The names of PlayfulIcon in SharedUI, with a capital.
PLAYFUL = ["Whale", "Octopus", "Crow", "Ermine", "Firefly", "Pushpin", "Paperclip",
           "Fox", "Owl", "Snail", "Chameleon", "Panda", "Penguin", "Bee"]

# The sizes of an app icon set of iOS with "All Sizes" in Xcode, in points, and their scales.
IOS_SIZES = [(20, (2, 3)), (29, (2, 3)), (38, (2, 3)), (40, (2, 3)), (60, (2, 3)), (64, (2, 3)), (68, (2,)),
             (76, (2,)), (83.5, (2,))]


def scaled(source, folder, name, size):
    png = os.path.join(folder, name)
    subprocess.run(["sips", "-Z", str(size), source, "--out", png], check=True, stdout=subprocess.DEVNULL)
    optimize_png(png, opaque=True)


def render_playful(name):
    source = os.path.join(ROOT, "Brand/playful-icons", name.lower() + ".png")
    icon_set = os.path.join(IOS_CATALOG, f"AppIcon{name}.appiconset")
    os.makedirs(icon_set, exist_ok=True)
    images = [(points, scale, f"icon-{round(points * scale)}.png") for points, scales in IOS_SIZES for scale in scales]
    for size in sorted({round(points * scale) for points, scale, _ in images}):
        scaled(source, icon_set, f"icon-{size}.png", size)
    write_set(icon_set, [{"filename": file, "idiom": "universal", "platform": "ios", "scale": f"{scale}x",
                          "size": f"{points}x{points}"} for points, scale, file in images])

    preview_set = os.path.join(IOS_CATALOG, f"IconPreview{name}.imageset")
    os.makedirs(preview_set, exist_ok=True)
    scaled(source, preview_set, "preview.png", PREVIEW)
    write_set(preview_set, [{"filename": "preview.png", "idiom": "universal"}])

    with tempfile.TemporaryDirectory() as work:
        export_dock_icon(work, ICON, source, "DockIcon" + name, "Default")
    return "DockIcon" + name


def main():
    if sys.argv[1:2] == ["--shrink-icon"]:
        for name in ("DockIconLight", "DockIconDark"):
            shrink(os.path.join(CATALOG, name + ".imageset", file_name(name)))
        return
    if sys.argv[1:2] == ["--playful"]:
        with concurrent.futures.ProcessPoolExecutor(max_workers=4) as pool:
            for name in pool.map(render_playful, PLAYFUL):
                print(name)
        return
    if sys.argv[1:2] == ["--ios"]:
        with tempfile.TemporaryDirectory() as work:
            for color in COLORS:
                for motif in MOTIFS:
                    render_ios(work, color, motif)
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
