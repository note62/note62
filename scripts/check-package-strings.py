#!/usr/bin/env python3
"""Fails when a text of a package has no key or no Czech translation in the catalog of an app (issue #1241).

A package without its own string catalog looks its texts up in the catalog of the app that runs it. A key that is
missing there is shown in English, and no build or test notices. This check reads the Swift sources of the packages,
collects the literals that are localized and looks each one up in the catalogs of the Mac app and of the iOS app.
It needs no Xcode (it runs in CI and in `make test-scripts`).

A literal is localized when it is
- in the first argument of `String(localized:)`, `LocalizedStringKey(…)`, `LocalizedStringResource(…)`, `indexText(…)`,
  of a SwiftUI view or of a modifier that takes a key,
- the `title:` or `message:` of a `NoticeStrip`,
- inside the body of a property or function typed `LocalizedStringKey` or `LocalizedStringResource`.

A call with `bundle:` and a key that the package has in its own `en.lproj` use the package and are skipped. A literal
inside `#if os(macOS)`, `os(iOS)`, `canImport(AppKit)` or `canImport(UIKit)` (and its `#else`) is looked up only in the
app that compiles it; any other condition counts for both apps. A new way of handing a literal to a localized
parameter has to be added here; keeping to the ways above is enough.

The compared keys ignore the kind of the format specifiers (`%@`, `%lld`, `%1$@`): the types of the interpolations
cannot be read from the source.
"""

import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

CATALOGS = {
    "Mac": "Apps/Note62-macOS/Localizable.xcstrings",
    "iOS": "Apps/Note62-iOS/Localizable.xcstrings",
}

APPS = frozenset(CATALOGS)
# The apps that compile the code under a condition, spaces removed; a condition not listed here counts for both.
CONDITIONS = {
    "os(macOS)": {"Mac"}, "canImport(AppKit)": {"Mac"}, "!os(iOS)": {"Mac"},
    "os(iOS)": {"iOS"}, "canImport(UIKit)": {"iOS"}, "!os(macOS)": {"iOS"}, "!canImport(AppKit)": {"iOS"},
    "canImport(UIKit)&&!canImport(AppKit)": {"iOS"},
}
# Texts that an app never shows: {(app, key): reason}. The key is written as in `find_texts`, with `%` for every
# interpolation. An entry whose text is gone from the packages fails the check, so the list cannot go stale.
EXCEPTIONS = {}

# Calls whose first argument is a key.
CALLS = {
    "LocalizedStringKey", "LocalizedStringResource", "indexText", "Text", "Button", "Label", "Toggle", "Section",
    "Picker", "TextField", "SecureField", "Menu", "Link", "LabeledContent", "ContentUnavailableView",
    "ProgressView", "DisclosureGroup", "GroupBox", "DatePicker", "Stepper", "CommandMenu", ".help",
    ".accessibilityLabel", ".accessibilityHint", ".accessibilityValue", ".navigationTitle", ".alert",
    ".confirmationDialog",
}
KEY_TYPE = r"LocalizedString(?:Key|Resource)\??"
SPECIFIER = re.compile(r"%%|%(?:\d+\$)?(?:lld|llu|ld|lu|lf|d|u|f|@)")


def lex(source):
    """The source with comments and string literals blanked out (same length), and the literals as
    (offset, text); every interpolation is `%` in the text."""
    code = list(source)
    literals = []

    def blank(start, end):
        for i in range(start, end):
            if code[i] != "\n":
                code[i] = " "

    def string(start):
        hashes = len(source[start:]) - len(source[start:].lstrip("#"))
        quote = '"""' if source.startswith('"""', start + hashes) else '"'
        end_mark = quote + "#" * hashes
        escape = "\\" + "#" * hashes
        i = start + hashes + len(quote)
        parts, inner = [], []
        while i < len(source) and not source.startswith(end_mark, i):
            if source.startswith(escape + "(", i):
                i = interpolation(i + len(escape) + 1, inner)
                parts.append("\x00")
            elif source.startswith(escape, i):
                parts.append(source[i:i + len(escape) + 1])
                i += len(escape) + 1
            else:
                parts.append(source[i])
                i += 1
        end = min(i + len(end_mark), len(source))
        text = "".join(parts)
        if quote == '"""':
            text = dedent(text)
        literals.append((start, unescape(text, "#" * hashes).replace("\x00", "%")))
        literals.extend(inner)
        return end

    def interpolation(i, inner):
        """Skips the code of `\\(…)`, collecting the literals in it; returns the offset behind the `)`."""
        depth = 1
        while i < len(source) and depth:
            if source[i] == '"':
                before = len(literals)
                i = string(i)
                inner.extend(literals[before:])
                del literals[before:]
                continue
            depth += {"(": 1, ")": -1}.get(source[i], 0)
            i += 1
        return i

    i = 0
    while i < len(source):
        if source.startswith("//", i):
            end = source.find("\n", i)
            end = len(source) if end < 0 else end
        elif source.startswith("/*", i):
            depth, end = 1, i + 2
            while end < len(source) and depth:
                if source.startswith("/*", end):
                    depth, end = depth + 1, end + 2
                elif source.startswith("*/", end):
                    depth, end = depth - 1, end + 2
                else:
                    end += 1
        elif source[i] == '"' or (source[i] == "#" and re.compile(r'#+"').match(source, i)):
            end = string(i)
        else:
            i += 1
            continue
        blank(i, end)
        if source[i] in '"#':
            code[i] = '"'  # keeps the place of the literal visible to the rules below
        i = end
    return "".join(code), literals


def dedent(text):
    """The value of a multiline literal: without its first and last line break and the indentation of the closing
    delimiter; a `\\` at the end of a line joins it with the next one."""
    lines = text.split("\n")
    indent = len(lines[-1])
    body = "\n".join(line[indent:] for line in lines[1:-1])
    return re.sub(r"(?<!\\)\\[ \t]*\n", "", body)


def unescape(text, hashes):
    values = {"n": "\n", "t": "\t", "r": "\r", "0": "\0", '"': '"', "'": "'", "\\": "\\"}

    def replace(match):
        if match.group(1):
            return chr(int(match.group(1), 16))
        return values.get(match.group(2), match.group(2))

    return re.sub(r"\\" + hashes + r"(?:u\{([0-9a-fA-F]+)\}|(.))", replace, text)


def open_call(code, offset):
    """The innermost call around `offset` as (name, offset of its `(`), and whether `offset` is in the first
    argument; (None, -1, False) outside any call."""
    depth, first = 0, True
    for i in range(offset - 1, -1, -1):
        c = code[i]
        if c in ")]}":
            depth += 1
        elif c in "([{":
            if depth:
                depth -= 1
            elif c == "(":
                name = re.search(r"(\.?)\b([A-Za-z_][\w.]*)\s*$", code[max(0, i - 80):i])
                if not name:
                    return None, i, first
                return name.group(1) + name.group(2), i, first
            elif c == "{":
                break
        elif c == "," and not depth:
            first = False
    return None, -1, False


def call_text(code, start):
    depth = 0
    for i in range(start, len(code)):
        depth += {"(": 1, ")": -1}.get(code[i], 0)
        if not depth:
            return code[start:i]
    return code[start:]


def key_bodies(code):
    """Ranges of the bodies of properties and functions typed as a key."""
    ranges = []
    for match in re.finditer(r"(?::|->)\s*" + KEY_TYPE + r"\s*\{", code):
        depth = 0
        for i in range(match.end() - 1, len(code)):
            depth += {"{": 1, "}": -1}.get(code[i], 0)
            if not depth:
                ranges.append((match.end(), i))
                break
    return ranges


def apps_of_lines(code):
    """For every line, the apps that compile it, from the `#if` conditions around it."""
    result, stack = [], []  # per open `#if`: (apps of the current branch, apps left for `#else`)
    for line in code.split("\n"):
        directive = re.match(r"\s*#(if|elseif|else|endif)\b(.*)", line)
        if directive:
            kind = directive.group(1)
            known = CONDITIONS.get(re.sub(r"\s+", "", directive.group(2)))
            if kind == "if":
                stack.append((frozenset(known or APPS), APPS - known if known else APPS))
            elif kind == "endif" and stack:
                stack.pop()
            elif kind == "else" and stack:
                stack[-1] = (stack[-1][1], stack[-1][1])
            elif stack:
                left = stack[-1][1]
                stack[-1] = (left & known, left - known) if known else (left, left)
        apps = APPS
        for branch, _ in stack:
            apps &= branch
        result.append(apps)
    return result


def find_texts(source):
    """The localized literals of a Swift file as (line, key, apps that compile it)."""
    code, literals = lex(source)
    bodies = key_bodies(code)
    apps = apps_of_lines(code)
    found = []
    for offset, text in literals:
        name, paren, first = open_call(code, offset)
        before = code[max(0, offset - 80):offset].rstrip()
        short = name if name is None or name.startswith(".") else name.split(".")[-1]
        localized = (
            any(start <= offset < end for start, end in bodies)
            or re.search(r":\s*" + KEY_TYPE + r"\s*=$", before) is not None
            or (first and name is not None and (name in CALLS or short in CALLS))
            or (first and short in ("String", "AttributedString") and code[paren + 1:offset].lstrip()
                .startswith("localized:"))
            or (name in ("NoticeStrip", "NoticeStrip.Action") and re.search(r"\b(title|message):$", before)
                is not None)
        )
        if not localized or (paren >= 0 and re.search(r"\bbundle:", call_text(code, paren))):
            continue
        if re.search(r"[^\W\d_]", text):  # a text without a letter needs no translation
            line = code.count("\n", 0, offset)
            found.append((line + 1, text, apps[line]))
    return found


def normalize(key):
    return SPECIFIER.sub("%", key)


def translated(entry):
    """Whether a catalog entry has a Czech text (or is marked as not to be translated)."""
    czech = entry.get("localizations", {}).get("cs", {})
    return entry.get("shouldTranslate") is False or "stringUnit" in czech or "variations" in czech


def own_keys(package):
    """The keys of the package's own string table, looked up with `bundle: .module`."""
    keys = set()
    for folder, _, files in os.walk(os.path.join(package, "Sources")):
        if os.path.basename(folder) == "en.lproj":
            for name in files:
                if name.endswith((".strings", ".stringsdict")):
                    with open(os.path.join(folder, name), encoding="utf-8") as f:
                        for pair in re.findall(r'(?:^"([^"]+)"\s*=|<key>([^<]+)</key>)', f.read(), re.MULTILINE):
                            keys.add(pair[0] or pair[1])
    return keys


def package_texts():
    """{key: {app: "file:line" of its first use there}} over the sources of all packages."""
    texts = {}
    base = os.path.join(ROOT, "Packages")
    for package in sorted(os.listdir(base)):
        own = own_keys(os.path.join(base, package))
        for folder, folders, files in os.walk(os.path.join(base, package, "Sources")):
            folders.sort()
            for name in sorted(files):
                if not name.endswith(".swift"):
                    continue
                path = os.path.join(folder, name)
                with open(path, encoding="utf-8") as f:
                    for line, key, apps in find_texts(f.read()):
                        if key in own:
                            continue
                        places = texts.setdefault(key, {})
                        for app in apps:
                            places.setdefault(app, f"{os.path.relpath(path, ROOT)}:{line}")
    return texts


def problems(texts, catalogs, exceptions):
    result = []
    for app, strings in catalogs.items():
        known = {}
        for key, entry in strings.items():
            known[normalize(key)] = known.get(normalize(key), False) or translated(entry)
        for key, places in texts.items():
            place = places.get(app)
            if place is None or (app, key) in exceptions:
                continue
            if key not in known:
                result.append(f"{place}: no key in the {app} catalog: {key!r}")
            elif not known[key]:
                result.append(f"{place}: no Czech translation in the {app} catalog: {key!r}")
    result.extend(f"exception for a text that no package has: {e!r}" for e in exceptions if e[1] not in texts)
    return result


def main():
    catalogs = {}
    for app, path in CATALOGS.items():
        with open(os.path.join(ROOT, path), encoding="utf-8") as f:
            catalogs[app] = json.load(f)["strings"]
    texts = package_texts()
    found = problems(texts, catalogs, EXCEPTIONS)
    if found:
        print("\n".join(found), file=sys.stderr)
        print(f"check-package-strings: {len(found)} problems. Add the key and its Czech translation to the catalog "
              "of the app (`%@` or `%lld` in place of an interpolation).", file=sys.stderr)
        sys.exit(1)
    print(f"check-package-strings: ok ({len(texts)} texts)")


if __name__ == "__main__":
    main()
