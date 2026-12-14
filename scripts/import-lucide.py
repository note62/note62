#!/usr/bin/env python3
"""Imports the Lucide icons the app uses into the resources of IconKitUI (issue #504, ADR 0011).

The icons come from one pinned version of the official npm package `lucide-static` (Packages/IconKit/LUCIDE_VERSION).
Only the icons listed in `AppIcon` are copied. Nothing is downloaded at build time: this script is the only place that
needs the network (or pass --from with an unpacked package), and its output is committed.

  scripts/import-lucide.py                 download lucide-static@<version> with `npm pack` and import
  scripts/import-lucide.py --from DIR      use an unpacked package (DIR holds `icons/` and `LICENSE`)
  scripts/import-lucide.py --check         verify that the icons match AppIcon and the pinned version

The SVGs are plain files in the `Icons` folder (an SVG in a compiled asset catalog did not render on macOS 15). They get
two changes so that the system renders them as templates: `currentColor` becomes black (the image is
tinted by the foreground style) and the `class` attribute and the license comment are dropped. A case whose name ends
in `-filled` is the icon of the same name without the suffix with its shapes filled (a star, a pin).
"""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KIT = os.path.join(ROOT, "Packages", "IconKit")
ENUM = os.path.join(KIT, "Sources", "IconKit", "AppIcon.swift")
ICONS = os.path.join(KIT, "Sources", "IconKitUI", "Icons")
# UIKit cannot read a standalone SVG, so iOS gets the same icons in a compiled asset catalog.
CATALOG = os.path.join(KIT, "Sources", "IconKitUI", "Resources", "Icons.xcassets")
NOTICES = os.path.join(ROOT, "THIRD_PARTY_NOTICES.md")

CASE = re.compile(r'^\s*case\s+\w+\s*=\s*"([a-z0-9-]+)"', re.MULTILINE)
CONTENTS = {
    "images": [{"filename": None, "idiom": "universal"}],
    "info": {"author": "xcode", "version": 1},
    "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"},
}

def version():
    with open(os.path.join(KIT, "LUCIDE_VERSION"), encoding="utf-8") as f:
        return f.read().strip()


def icon_names():
    with open(ENUM, encoding="utf-8") as f:
        names = CASE.findall(f.read())
    if len(names) != len(set(names)):
        sys.exit("AppIcon has two cases with the same icon")
    return names


def convert(svg, filled):
    svg = re.sub(r"<!--.*?-->\s*", "", svg, flags=re.DOTALL)
    svg = re.sub(r'\s+class="[^"]*"', "", svg)
    svg = svg.replace("currentColor", "#000000")
    if filled:
        svg = svg.replace('fill="none"', 'fill="#000000"', 1)
    return svg


def write_icon(name, svg):
    with open(os.path.join(ICONS, name + ".svg"), "w", encoding="utf-8") as f:
        f.write(svg)
    folder = os.path.join(CATALOG, name + ".imageset")
    os.makedirs(folder, exist_ok=True)
    contents = json.loads(json.dumps(CONTENTS))
    contents["images"][0]["filename"] = name + ".svg"
    with open(os.path.join(folder, "Contents.json"), "w", encoding="utf-8") as f:
        json.dump(contents, f, indent=2)
        f.write("\n")
    with open(os.path.join(folder, name + ".svg"), "w", encoding="utf-8") as f:
        f.write(svg)


def do_import(source):
    names = icon_names()
    with open(os.path.join(source, "LICENSE"), encoding="utf-8") as f:
        license_text = f.read()
    for folder in (ICONS, CATALOG):
        if os.path.isdir(folder):
            shutil.rmtree(folder)
        os.makedirs(folder)
    with open(os.path.join(CATALOG, "Contents.json"), "w", encoding="utf-8") as f:
        json.dump({"info": {"author": "xcode", "version": 1}}, f, indent=2)
        f.write("\n")
    for name in names:
        filled = name.endswith("-filled")
        base = name[: -len("-filled")] if filled else name
        path = os.path.join(source, "icons", base + ".svg")
        if not os.path.isfile(path):
            sys.exit(f"Lucide {version()} has no icon '{base}' (case '{name}')")
        with open(path, encoding="utf-8") as f:
            write_icon(name, convert(f.read(), filled))
    print(f"Imported {len(names)} icons of Lucide {version()}.")
    if os.path.isfile(NOTICES):
        with open(NOTICES, encoding="utf-8") as f:
            if license_text.strip() not in f.read():
                print("WARNING: the license text of this Lucide version differs from THIRD_PARTY_NOTICES.md; update it.")


def check():
    names = set(icon_names())
    have = {f[: -len(".svg")] for f in os.listdir(ICONS) if f.endswith(".svg")}
    problems = [f"no asset for {n}" for n in sorted(names - have)] + [f"unused asset {n}" for n in sorted(have - names)]
    sets = {f[: -len(".imageset")] for f in os.listdir(CATALOG) if f.endswith(".imageset")}
    problems += [f"no catalog image for {n}" for n in sorted(names - sets)]
    problems += [f"unused catalog image {n}" for n in sorted(sets - names)]
    for name in sorted(names & sets & have):
        with open(os.path.join(ICONS, name + ".svg"), "rb") as a, open(
            os.path.join(CATALOG, name + ".imageset", name + ".svg"), "rb"
        ) as b:
            if a.read() != b.read():
                problems.append(f"catalog image {name} differs from Icons/{name}.svg")
    for line in problems:
        print(line)
    return 1 if problems else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--from", dest="source", help="unpacked lucide-static package")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    if args.check:
        sys.exit(check())
    if args.source:
        do_import(args.source)
        return
    with tempfile.TemporaryDirectory() as tmp:
        subprocess.run(["npm", "pack", f"lucide-static@{version()}", "--silent"], cwd=tmp, check=True)
        tarball = next(f for f in os.listdir(tmp) if f.endswith(".tgz"))
        subprocess.run(["tar", "xzf", tarball], cwd=tmp, check=True)
        do_import(os.path.join(tmp, "package"))


if __name__ == "__main__":
    main()
