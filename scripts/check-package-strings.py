#!/usr/bin/env python3
"""Fails when a text of a package or an app has no key or no translation in its catalog (issues #1241, #1562).

A package without its own string catalog looks its texts up in the catalog of the app that runs it. A key that is
missing there is shown in English, and no build or test notices. This check reads the Swift sources of the packages
and of the apps and collects the literals that are localized. A text of a package is looked up in the catalogs of the
Mac app and of the iOS app, a text of an app or an extension in the catalog of every target that compiles it
(`TARGETS`). It needs no Xcode (it runs in CI and in `make test-scripts`).

A literal is localized when it is
- in the first argument of `String(localized:)`, `LocalizedStringKey(…)`, `LocalizedStringResource(…)`, `indexText(…)`,
  of a SwiftUI view or of a modifier that takes a key,
- the `title:` or `message:` of a `NoticeStrip`,
- inside the body of a property or function typed `LocalizedStringKey` or `LocalizedStringResource`.

`Text(verbatim:)` is not translated and is skipped. So are a call with `bundle:` and a key that the package has in its
own `en.lproj`, which use the package. A literal inside `#if os(macOS)`, `os(iOS)`, `canImport(AppKit)` or `canImport(UIKit)` (and its `#else`) is looked up only in the
app that compiles it; any other condition counts for both apps. A new way of handing a literal to a localized
parameter has to be added here; keeping to the ways above is enough.

Besides the texts of the sources, every entry of every catalog in Apps (the names of the file types and the usage texts
of `InfoPlist.xcstrings`, the phrases of the shortcuts, …) needs every language, and every string table of a package
has to exist in every language with the same keys. The languages are `TextLanguage.allCases` (#1565).
An English text with a number and a plural noun (`%lld files`) needs plural forms, or a reason in `WITHOUT_PLURALS`.

The compared keys ignore the kind of the format specifiers (`%@`, `%lld`, `%1$@`): the types of the interpolations
cannot be read from the source.
"""

import json
import os
import plistlib
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

LANGUAGE_FILE = "Packages/VaultKit/Sources/VaultKit/TextLanguage.swift"


def languages_of(source):
    """The codes of `TextLanguage.allCases`, the source language first. A case that is not there is only prepared."""
    codes = dict(re.findall(r'^    case (\w+) = "([\w-]+)"$', source, re.MULTILINE))
    names = re.search(r"static let allCases: \[TextLanguage\] = \[([^\]]*)\]", source)
    languages = [codes.get(name.strip().removeprefix(".")) for name in names.group(1).split(",")] if names else []
    if languages[:1] != ["en"] or None in languages:
        raise SystemExit(f"check-package-strings: cannot read the languages of {LANGUAGE_FILE}")
    return tuple(languages)


# The languages every text needs. The first one is the source: its text may be the key itself.
with open(os.path.join(ROOT, LANGUAGE_FILE), encoding="utf-8") as language_file:
    LANGUAGES = languages_of(language_file.read())

# Every target with a catalog: the app whose `#if` branches it compiles, the catalog, and its sources (project.yml).
TARGETS = {
    "Mac": ("Mac", "Apps/Note62-macOS/Localizable.xcstrings",
            ["Apps/Note62-macOS", "Apps/Note62-macOS-Direct", "Apps/Note62-Intents"]),
    "iOS": ("iOS", "Apps/Note62-iOS/Localizable.xcstrings",
            ["Apps/Note62-iOS", "Apps/Note62-iOS-Shared", "Apps/Note62-Intents"]),
    "iOS widgets": ("iOS", "Apps/Note62-iOS-Widgets/Localizable.xcstrings",
                    ["Apps/Note62-iOS-Widgets", "Apps/Note62-iOS-Shared"]),
    "Mac share extension": ("Mac", "Apps/Note62-ShareExtension/Localizable.xcstrings", ["Apps/Note62-ShareExtension"]),
    "iOS share extension": ("iOS", "Apps/Note62-iOS-ShareExtension/Localizable.xcstrings", [
        "Apps/Note62-iOS-ShareExtension", "Apps/Note62-ShareExtension/ShareModel.swift",
        "Apps/Note62-ShareExtension/SharedContent.swift", "Apps/Note62-ShareExtension/SharePalette.swift"]),
}
# Folders of Apps that show no text and have no catalog.
WITHOUT_TEXTS = {"Apps/Note62-DockTile"}

APPS = frozenset({"Mac", "iOS"})
# The apps that compile the code under a condition, spaces removed; a condition not listed here counts for both.
CONDITIONS = {
    "os(macOS)": {"Mac"}, "canImport(AppKit)": {"Mac"}, "!os(iOS)": {"Mac"},
    "os(iOS)": {"iOS"}, "canImport(UIKit)": {"iOS"}, "!os(macOS)": {"iOS"}, "!canImport(AppKit)": {"iOS"},
    "canImport(UIKit)&&!canImport(AppKit)": {"iOS"},
}
# Texts that a target never shows: {(target, key): reason}. The key is written as in `find_texts`, with `%` for every
# interpolation. An entry whose text is gone from the sources fails the check, so the list cannot go stale.
EXCEPTIONS = {}

# English texts with a number and a plural noun that need no plural forms, with the reason.
WITHOUT_PLURALS = {
    "After %lld minutes": "one minute has its own text",
    "A message can hold up to %lld images.": "a fixed limit",
    "A message can hold up to %lld images and %lld files.": "a fixed limit",
    "Showing the first %lld differences of each kind.": "a fixed limit",
    "The agent used more than %lld rounds of tools and was stopped.": "a fixed limit",
    "The text is too long (more than %lld characters).": "a fixed limit",
    "Show all %lld tasks of the day": "only for more than four tasks",
    "Downloading: %1$lld of %2$lld files": "the total of a progress",
    "Uploading %lld of %lld files…": "the total of a progress",
    "%1$lld of %2$lld images downloaded": "the total of a progress",
}
COUNTED_NOUN = re.compile(r"%(?:\d+\$)?lld (?:\w+ ){0,2}?\w+s\b")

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
        if paren >= 0 and re.search(r"\bverbatim:\s*$", before):
            continue
        if re.search(r"[^\W\d_]", text):  # a text without a letter needs no translation
            line = code.count("\n", 0, offset)
            found.append((line + 1, text, apps[line]))
    return found


def normalize(key):
    return SPECIFIER.sub("%", key)


def missing_languages(entry):
    """The languages of `LANGUAGES` without a text in a catalog entry (none when it is not to be translated)."""
    if entry.get("shouldTranslate") is False:
        return set()
    texts = entry.get("localizations", {})
    return {language for language in LANGUAGES[1:]
            if not {"stringUnit", "variations", "substitutions"} & set(texts.get(language, {}))}


def table_keys(path):
    """The keys of a `.strings` or `.stringsdict` file; for the latter the keys of its texts only."""
    with open(path, "rb") as f:
        data = f.read()
    if path.endswith(".stringsdict"):
        return set(plistlib.loads(data))
    return set(re.findall(r'^"((?:[^"\\]|\\.)+)"\s*=', data.decode("utf-8"), re.MULTILINE))


def tables(package):
    """The string tables of a package as {path of the table without its language: {language: keys}}."""
    result = {}
    for folder, _, files in os.walk(os.path.join(package, "Sources")):
        parent, name = os.path.split(folder)
        if name.endswith(".lproj"):
            for file in sorted(files):
                if file.endswith((".strings", ".stringsdict")):
                    table = os.path.join(os.path.relpath(parent, ROOT), file)
                    result.setdefault(table, {})[name.removesuffix(".lproj")] = table_keys(os.path.join(folder, file))
    return result


def own_keys(package):
    """The keys of the package's own string table, looked up with `bundle: .module`."""
    return set().union(*(languages.get(LANGUAGES[0], set()) for languages in tables(package).values()))


def table_problems(table, languages):
    """What a string table misses, or has too much, in a language compared with the source language."""
    source = languages.get(LANGUAGES[0], set())
    result = []
    for language in LANGUAGES:
        keys = languages.get(language)
        if keys is None:
            result.append(f"{table}: no table in {language}")
            continue
        result.extend(f"{table}: no translation ({language}): {key!r}" for key in sorted(source - keys))
        result.extend(f"{table}: not in {LANGUAGES[0]}, but in {language}: {key!r}" for key in sorted(keys - source))
    return result


def entry_problems(path, strings):
    """The entries of a catalog without a text in a language, whether a source uses them or not."""
    return [f"{path}: no translation ({', '.join(sorted(missing))}): {key!r}"
            for key, missing in ((key, missing_languages(entry)) for key, entry in strings.items()) if missing]


def plural_problems(path, strings):
    """The texts like `%lld files` without plural forms: they read "1 files" for one."""
    result = []
    for key, entry in strings.items():
        english = entry.get("localizations", {}).get(LANGUAGES[0], {})
        text = english.get("stringUnit", {}).get("value", key)
        if {"variations", "substitutions"} & set(english) or text in WITHOUT_PLURALS:
            continue
        if COUNTED_NOUN.search(text):
            result.append(f"{path}: needs plural forms, or a line in WITHOUT_PLURALS: {key!r}")
    return result


def app_catalogs():
    """Every string catalog of Apps."""
    apps = os.path.join(ROOT, "Apps")
    return sorted(os.path.relpath(os.path.join(folder, name), ROOT)
                  for folder, _, files in os.walk(apps) for name in files if name.endswith(".xcstrings"))


def load_catalog(path):
    with open(os.path.join(ROOT, path), encoding="utf-8") as f:
        return json.load(f)["strings"]


def swift_files(path):
    """The Swift files of a folder below the root of the repository, or the file itself."""
    path = os.path.join(ROOT, path)
    if os.path.isfile(path):
        yield path
    for folder, folders, files in os.walk(path):
        folders.sort()
        for name in sorted(files):
            if name.endswith(".swift"):
                yield os.path.join(folder, name)


def collect_texts():
    """{key: {target: "file:line" of its first use there}} over the sources of all packages and apps."""
    texts = {}

    def add(path, targets, own=frozenset()):
        with open(path, encoding="utf-8") as f:
            for line, key, apps in find_texts(f.read()):
                if key in own:
                    continue
                for target in targets:
                    if TARGETS[target][0] in apps:
                        texts.setdefault(key, {}).setdefault(target, f"{os.path.relpath(path, ROOT)}:{line}")

    for package in sorted(os.listdir(os.path.join(ROOT, "Packages"))):
        own = own_keys(os.path.join(ROOT, "Packages", package))
        for path in swift_files(f"Packages/{package}/Sources"):
            add(path, sorted(APPS), own)
    for target, (_, _, sources) in TARGETS.items():
        for source in sources:
            for path in swift_files(source):
                add(path, [target])
    return texts


def unknown_folders(folders):
    """Folders of Apps that no target of `TARGETS` reads, so that a new one is not forgotten."""
    known = WITHOUT_TEXTS.union(*(sources for _, _, sources in TARGETS.values()))
    return [f"{folder}: add it to TARGETS or WITHOUT_TEXTS" for folder in folders if folder not in known]


def problems(texts, catalogs, exceptions):
    result = []
    for target, strings in catalogs.items():
        known = {}
        for key, entry in strings.items():
            missing = missing_languages(entry)
            known[normalize(key)] = known.get(normalize(key), missing) & missing
        for key, places in texts.items():
            place = places.get(target)
            if place is None or (target, key) in exceptions:
                continue
            if key not in known:
                result.append(f"{place}: no key in the {target} catalog: {key!r}")
            elif known[key]:
                languages = ", ".join(sorted(known[key]))
                result.append(f"{place}: no translation ({languages}) in the {target} catalog: {key!r}")
    result.extend(f"exception for a text that is not in the sources: {e!r}" for e in exceptions if e[1] not in texts)
    return result


def main():
    if sys.argv[1:] == ["--languages"]:  # for scripts/check-ios-archive.sh
        print("\n".join(LANGUAGES))
        return
    catalogs = {target: load_catalog(path) for target, (_, path, _) in TARGETS.items()}
    folders = sorted(entry.name for entry in os.scandir(os.path.join(ROOT, "Apps")) if entry.is_dir())
    texts = collect_texts()
    found = unknown_folders([f"Apps/{name}" for name in folders]) + problems(texts, catalogs, EXCEPTIONS)
    for path in app_catalogs():
        strings = load_catalog(path)
        found += entry_problems(path, strings) + plural_problems(path, strings)
    for package in sorted(os.listdir(os.path.join(ROOT, "Packages"))):
        for table, languages in sorted(tables(os.path.join(ROOT, "Packages", package)).items()):
            found += table_problems(table, languages)
    if found:
        print("\n".join(found), file=sys.stderr)
        print(f"check-package-strings: {len(found)} problems. Add the key and its translations to the catalog "
              "of the target (`%@` or `%lld` in place of an interpolation).", file=sys.stderr)
        sys.exit(1)
    print(f"check-package-strings: ok ({len(texts)} texts)")


if __name__ == "__main__":
    main()
