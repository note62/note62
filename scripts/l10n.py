#!/usr/bin/env python3
"""The translations of the apps: work lists, checks and writing a language into the catalogs (docs/24-preklady.md).

A language is translated in `l10n/<code>/`, outside the catalogs, so that a half-finished one never reaches an app:
- `notes.json`, `tasks.json`, `sync.json`, `app.json`: the translations, `{key: text}`, one text per line,
- `source/<area>.json`: the English texts the translations of an area were made from, only for the keys that are not
  the text itself,
- `glossary.md`: the words and the tone.

    scripts/l10n.py export <folder> [--language <code>]   work lists; with a language only what it still misses
    scripts/l10n.py check [--strict] [<code> …]           checks the translations (every language by default)
    scripts/l10n.py format <code>                         sorts the files and puts one text on a line
    scripts/l10n.py accept <code> [<key> …]               records the English texts of new (or the named) translations
    scripts/l10n.py write <code> …                        writes complete languages into all catalogs and tables

The value of a key is the text, or the plural forms (`{"one": "…", "other": "…"}`). A text with more counted things
is `{"text": "%#@notes@, %#@files@", "notes": {"one": …}, "files": {"one": …}}`. A key has one translation in all
catalogs; a catalog that needs another one has the entry `<key>@@<name of the catalog>` besides it.
"""

import argparse
import collections
import importlib.util
import json
import os
import plistlib
import re
import sys
from xml.sax.saxutils import escape

SCRIPTS = os.path.dirname(os.path.abspath(__file__))


def load_check():
    spec = importlib.util.spec_from_file_location("check", os.path.join(SCRIPTS, "check-package-strings.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


strings = load_check()
ROOT = strings.ROOT

AREAS = ("notes", "tasks", "sync", "app")
# The plural forms of a language (CLDR, whole numbers). A new language is added here.
PLURAL_FORMS = {
    "de": ("one", "other"),
    "es": ("one", "many", "other"),
    "fr": ("one", "many", "other"),
}
# Every place with texts: the name used in the work lists and in exceptions -> the catalog, or the folder with `.lproj`.
CATALOGS = {
    **{name: path for name, (_, path, _) in strings.TARGETS.items()},
    "Shortcuts phrases": "Apps/Note62-Intents/AppShortcuts.xcstrings",
    "Mac info": "Apps/Note62-macOS/InfoPlist.xcstrings",
    "iOS info": "Apps/Note62-iOS/InfoPlist.xcstrings",
    "Mac share extension info": "Apps/Note62-ShareExtension/InfoPlist.xcstrings",
    "iOS share extension info": "Apps/Note62-iOS-ShareExtension/InfoPlist.xcstrings",
}
TABLES = {
    "EditorKit": "Packages/EditorKit/Sources/EditorKit/Resources",
    "PreviewKit": "Packages/PreviewKit/Sources/PreviewKit/Resources",
    "ThemeKit": "Packages/ThemeKit/Sources/ThemeKit/Resources",
}
EXCEPTION = "@@"
# More words that find a command of the slash menu; a language may have none.
MAY_BE_EMPTY = "slash.keywords."

# The area of a new text: the first rule that matches decides for a place, the majority of the places for the text.
# A text that some language has already translated keeps its area.
AREA_RULES = [(area, re.compile(pattern)) for area, pattern in (
    ("app", r"agent|acp|mcp"),
    ("tasks", r"habit|journal|task|widget|intents/|shortcuts phrases|saveview|viewquery|savedviews|duepopover|badge"
              r"|view(bar|block|calendar|kanban|table|status|panel|name|edit|summary|presentation|skit)|quickbuttons"
              r"|recurrence|today|menubar|menuwindow|capture|homescreen"),
    ("sync", r"sync|lock|encrypt|protect|password|recovery|conflict|histor(y|ies)|version|trash|vault(library|location"
             r"|settings|actions|container|id)|newvault|servervault|gitk|/git|security|privacycover|readablefiles"
             r"|welcome"),
    ("app", r"settings|appearance|theme|about|licen[sc]e|updater|support|dock|appicon|language|share|diagnostics"
            r"|provider|shortcutrecorder|ribbon|preferences|info$"),
    ("notes", r"."),
)]
AREA_OF_KEY = [(area, re.compile(pattern)) for area, pattern in (
    ("tasks", r"^(date|recurrence|task|habit|journal|view)[.s]"),
    ("app", r"^(theme|package\.error)\."),
)]

Item = collections.namedtuple("Item", "key english czech catalogs")
"""A text to translate: the key as in the files of `l10n`, its values in the form of those files, and the catalogs."""


# MARK: - Reading the catalogs

def catalog_value(entry):
    """The text of one language in a catalog in the form of the files of `l10n`; None when there is none."""
    if not entry:
        return None
    if "variations" in entry:
        return plural_value(entry["variations"])
    text = entry.get("stringUnit", {}).get("value")
    if "substitutions" in entry:
        parts = {name: plural_value(part["variations"]) for name, part in entry["substitutions"].items()}
        return {"text": text, **parts}
    return text


def plural_value(variations):
    if set(variations) != {"plural"}:
        raise SystemExit(f"l10n: only plural variations are supported, not {sorted(variations)}")
    return {form: value["stringUnit"]["value"] for form, value in variations["plural"].items()}


def read_table(folder, language):
    """The texts of a `.strings` table and its `.stringsdict` as {key: value}."""
    path = os.path.join(folder, f"{language}.lproj", "Localizable.strings")
    result = {}
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            for match in TABLE_LINE.finditer(f.read()):
                result[unescape(match.group(1))] = unescape(match.group(2))
        if len(result) != len(strings.table_keys(path)):  # such a line would stay English in another language
            raise SystemExit(f'l10n: {path}: a text is not written as "key" = "text"; on one line')
    path += "dict"
    if os.path.exists(path):
        with open(path, "rb") as f:
            for key, entry in plistlib.load(f).items():
                variable = plural_variable(key, entry)
                result[key] = {form: text for form, text in entry[variable].items() if not form.startswith("NSString")}
    return result


TABLE_LINE = re.compile(r'^"((?:[^"\\]|\\.)+)" = "((?:[^"\\]|\\.)*)";$', re.MULTILINE)


def plural_variable(key, entry):
    match = re.fullmatch(r"%#@(\w+)@", entry["NSStringLocalizedFormatKey"])
    if not match:
        raise SystemExit(f"l10n: the format of {key!r} in a .stringsdict has to be one variable")
    return match.group(1)


def unescape(text):
    return strings.unescape(text, "")


def escape_table(text):
    return text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\t", "\\t")


def read_sources():
    """{name of the catalog: {key: (English, Czech)}} of everything that is to be translated."""
    result = {}
    for name, path in CATALOGS.items():
        with open(os.path.join(ROOT, path), encoding="utf-8") as f:
            entries = json.load(f)["strings"]
        result[name] = {}
        for key, entry in entries.items():
            if entry.get("shouldTranslate") is not False:
                texts = entry.get("localizations", {})
                result[name][key] = (catalog_value(texts.get("en")) or key, catalog_value(texts.get("cs")))
    for name, path in TABLES.items():
        english, czech = (read_table(os.path.join(ROOT, path), language) for language in ("en", "cs"))
        result[name] = {key: (text, czech.get(key)) for key, text in english.items()}
    return result


def items_of(sources):
    """The texts to translate as {key in the files of `l10n`: Item}. A catalog whose English text of a key differs from
    the first one gets its own item, `<key>@@<catalog>`."""
    result = {}
    for catalog, entries in sources.items():
        for key, (english, czech) in entries.items():
            first = result.get(key)
            if first is None:
                result[key] = Item(key, english, czech, [catalog])
            elif first.english == english:
                first.catalogs.append(catalog)
            else:
                own = key + EXCEPTION + catalog
                result[own] = Item(own, english, czech, [catalog])
    return result


def unknown_catalogs():
    """The catalogs and tables in the repository that this script does not know, so that a new one is not forgotten."""
    found = set()
    for folder in ("Apps", "Packages"):
        for path, folders, files in os.walk(os.path.join(ROOT, folder)):
            folders[:] = [name for name in folders if name not in (".build", "node_modules", "Tests")]
            relative = os.path.relpath(path, ROOT)
            found.update(os.path.join(relative, name) for name in files if name.endswith(".xcstrings"))
            found.update(relative for name in folders if name == "en.lproj")
    return [f"{path}: add it to CATALOGS or TABLES of scripts/l10n.py"
            for path in sorted(found - set(CATALOGS.values()) - set(TABLES.values()))]


# MARK: - The files of a language

def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"the key {key!r} is there twice")
        result[key] = value
    return result


def render(entries):
    """The canonical text of a file: sorted by key, one text per line."""
    lines = [f"  {json.dumps(key, ensure_ascii=False)}: {json.dumps(entries[key], ensure_ascii=False)}"
             for key in sorted(entries)]
    return "{\n" + ",\n".join(lines) + "\n}\n" if lines else "{}\n"


class Language:
    """The files of one language in `l10n`."""

    def __init__(self, code):
        self.code = code
        self.folder = os.path.join(ROOT, "l10n", code)
        self.areas = {area: self.read(area) for area in AREAS}
        self.sources = {area: self.read(os.path.join("source", area)) for area in AREAS}
        self.texts = {key: value for entries in self.areas.values() for key, value in entries.items()}

    def path(self, name):
        return os.path.join(self.folder, name + ".json")

    def read(self, name):
        if not os.path.exists(self.path(name)):
            return {}
        with open(self.path(name), encoding="utf-8") as f:
            try:
                value = json.load(f, object_pairs_hook=unique)
            except ValueError as error:
                raise SystemExit(f"l10n: {self.code}/{name}.json: {error}") from None
        if not isinstance(value, dict):
            raise SystemExit(f"l10n: {self.code}/{name}.json: not an object")
        return value

    def files(self):
        """{name of a file without `.json`: its entries}."""
        return {**self.areas, **{os.path.join("source", area): entries for area, entries in self.sources.items()}}

    def write(self, name, entries):
        write_if_changed(self.path(name), render(entries))

    def text(self, key, catalog):
        """The translation of a key for one catalog."""
        return self.texts.get(key + EXCEPTION + catalog, self.texts.get(key))


def write_if_changed(path, text):
    if os.path.exists(path):
        with open(path, encoding="utf-8", newline="") as f:
            if f.read() == text:
                return False
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(text)
    return True


def languages():
    folder = os.path.join(ROOT, "l10n")
    if not os.path.isdir(folder):
        return []
    return sorted(entry.name for entry in os.scandir(folder) if entry.is_dir())


# MARK: - Checks

PLACEHOLDER = re.compile(r"%%|%(?:(\d+)\$)?(#@\w+@|\d*(?:\.\d+)?(?:lld|llu|ld|lu|lf|d|u|f|@)|arg)|\$\{\w+\}")


def placeholders(text):
    """The placeholders of a text in the order of the arguments, so that `%2$@ %1$@` equals `%@ %@`. None when a text
    mixes numbered and plain ones."""
    arguments, others, numbered = [], [], set()
    for match in PLACEHOLDER.finditer(text):
        if match.group(2) is None:
            others.append(match.group())
        else:
            numbered.add(match.group(1) is not None)
            arguments.append((int(match.group(1) or len(arguments) + 1), match.group(2)))
    if len(numbered) > 1:
        return None
    return sorted(set(arguments)), sorted(others)


def text_problems(text, allowed, key=""):
    """What is wrong with one text; `allowed` are the English texts whose placeholders it may have."""
    if not isinstance(text, str):
        return ["not a text"]
    if not text.strip():
        return [] if key.startswith(MAY_BE_EMPTY) and not text else ["the text is empty"]
    result = []
    if placeholders(text) not in [placeholders(english) for english in allowed]:
        result.append(f"other placeholders than {allowed[-1]!r}")
    elif PLACEHOLDER.search(allowed[-1]) and "%" in PLACEHOLDER.sub("", text):
        result.append("a percent sign in a text with placeholders is written %%")
    english = allowed[-1]
    if text[0].isspace() != english[:1].isspace() or text[-1].isspace() != english[-1:].isspace():
        result.append("other spaces at the start or the end than in English")
    return result


def plural_problems(value, english, forms):
    if not isinstance(value, dict):
        return [f"needs the plural forms {', '.join(forms)}"]
    if set(value) != set(forms):
        return [f"has the plural forms {', '.join(value)} instead of {', '.join(forms)}"]
    result = []
    for form, text in value.items():
        # Only the form for one thing may leave the number out ("a year ago"), and only where English does.
        allowed = [english["one"], english["other"]] if form == "one" else [english["other"]]
        result += [f"{form}: {problem}" for problem in text_problems(text, allowed)]
    return result


def value_problems(key, value, english, forms):
    """What is wrong with the translation `value` of a text."""
    if isinstance(english, str):
        return ["has plural forms, English does not"] if isinstance(value, dict) else text_problems(
            value, [english], key)
    if "text" not in english:
        return plural_problems(value, english, forms)
    if not isinstance(value, dict) or set(value) != set(english):
        return [f"needs the parts {', '.join(english)}"]
    result = text_problems(value["text"], [english["text"]])
    for name in english:
        if name != "text":
            result += [f"{name}: {problem}" for problem in plural_problems(value[name], english[name], forms)]
    return result


def base_item(key, items, sources):
    """The item a key of a file translates; an exception `<key>@@<catalog>` may be made for any catalog of the key."""
    if key in items:
        return items[key]
    base, mark, catalog = key.rpartition(EXCEPTION)
    if mark and base in items and base in sources.get(catalog, {}):
        return items[base]
    return None


def check_language(language, items, sources):
    """(errors, missing keys) of a language."""
    if language.code not in PLURAL_FORMS:
        return [f"{language.code}: add its plural forms to PLURAL_FORMS of scripts/l10n.py"], []
    forms = PLURAL_FORMS[language.code]
    errors, seen = [], {}
    for name, entries in language.files().items():
        if os.path.exists(language.path(name)):
            with open(language.path(name), encoding="utf-8", newline="") as f:
                if f.read() != render(entries):
                    errors.append(f"{language.code}/{name}.json: not sorted with one text per line, "
                                  f"run scripts/l10n.py format {language.code}")
    for area, entries in language.areas.items():
        source = language.sources[area]
        for key, value in entries.items():
            place = f"{language.code}/{area}.json: {key!r}"
            if key in seen:
                errors.append(f"{place}: is in {seen[key]}.json too")
            seen[key] = area
            item = base_item(key, items, sources)
            if item is None:
                errors.append(f"{place}: no catalog has this key")
                continue
            errors += [f"{place}: {problem}" for problem in value_problems(key, value, item.english, forms)]
            if item.english != item.key:
                if key not in source:
                    errors.append(f"{place}: its English text is not recorded, "
                                  f"run scripts/l10n.py accept {language.code}")
                elif source[key] != item.english:
                    errors.append(f"{place}: the English text has changed from {show(source[key])} to "
                                  f"{show(item.english)}; translate it again, then run scripts/l10n.py accept "
                                  f"{language.code} with this key")
        for key in source:
            if key not in entries:
                errors.append(f"{language.code}/source/{area}.json: {key!r}: has no translation in {area}.json, "
                              f"run scripts/l10n.py accept {language.code}")
    return errors, sorted(key for key in items if key not in seen)


def show(value):
    return value if isinstance(value, str) and "\n" not in value else json.dumps(value, ensure_ascii=False)


def area_conflicts(all_languages):
    """Keys that are in another area in another language."""
    known, result = {}, []
    for language in all_languages:
        for area, entries in language.areas.items():
            for key in entries:
                code, first = known.setdefault(key, (language.code, area))
                if first != area and code != language.code:
                    result.append(f"{language.code}/{area}.json: {key!r}: is in {first}.json in {code}")
    return result


# MARK: - Work lists

def places_of_keys(items):
    """{key: places in the code}: where a text is localized, or else any literal with the same text."""
    exact, literal = collections.defaultdict(list), collections.defaultdict(list)
    folders = [f"Packages/{name}/Sources" for name in sorted(os.listdir(os.path.join(ROOT, "Packages")))]
    folders += [f"Apps/{name}" for name in sorted(os.listdir(os.path.join(ROOT, "Apps")))]
    for folder in folders:
        for path in strings.swift_files(folder):
            with open(path, encoding="utf-8") as f:
                source = f.read()
            relative = os.path.relpath(path, ROOT)
            for line, key, _ in strings.find_texts(source):
                exact[key].append(f"{relative}:{line}")
            for offset, text in strings.lex(source)[1]:
                literal[text].append(f"{relative}:{source.count(chr(10), 0, offset) + 1}")
    patterns = [(text, re.compile(re.escape(text).replace("%", ".+"))) for text in literal
                if re.fullmatch(r"\w[\w.]*\.%[\w.%]*", text)]
    result = {}
    for key in items:
        name = strings.normalize(key.partition(EXCEPTION)[0])
        found = exact.get(name) or literal.get(name)
        if not found and items[key].catalogs[0] in TABLES:  # a key put together in code: "date.repeat.\\(unit)"
            found = [place for text, pattern in patterns if pattern.fullmatch(name) for place in literal[text]]
        result[key] = list(dict.fromkeys(found or []))
    return result


def is_unused(item, places):
    """Whether no code has the text of an app: it can be deleted from the catalogs and is not worth translating. The
    names in the info lists and the parameters of the shortcuts (`${text}`) are not literals."""
    return not places and any(name in strings.TARGETS for name in item.catalogs) and "${" not in item.key


def area_of(key, catalogs, places):
    if "${" in key:  # the parameters of the shortcuts
        return "tasks"
    for area, pattern in AREA_OF_KEY:
        if catalogs[0] in TABLES and pattern.search(key):
            return area
    votes = collections.Counter()
    for place in places or catalogs:
        path = place.removeprefix("Packages/SharedUI/Sources/SharedUI/").lower()
        votes[next(area for area, pattern in AREA_RULES if pattern.search(path))] += 1
    return max(AREAS, key=lambda area: votes[area])


def unused_keys(items):
    places = places_of_keys(items)
    return {key for key, item in items.items() if is_unused(item, places[key])}


def work_lists(items, sources, all_languages):
    """{area: [text]} of all texts; every text is in the area where a language already has it."""
    places = places_of_keys(items)
    known = {key: area for language in all_languages for area, entries in language.areas.items() for key in entries}
    result = {area: [] for area in AREAS}
    for key in sorted(items):
        item = items[key]
        if is_unused(item, places[key]):
            print(f"l10n: no code uses {key!r}, delete it from the catalogs ({', '.join(item.catalogs)})")
            continue
        name = key.partition(EXCEPTION)[0]
        area = known.get(key) or known.get(name) or area_of(name, item.catalogs, places[key])
        text = {"key": key, "english": item.english, "czech": item.czech, "plural": isinstance(item.english, dict),
                "catalogs": item.catalogs, "places": places[key][:6]}
        czech = {}
        for catalog in item.catalogs:
            czech.setdefault(json.dumps(sources[catalog][name][1], ensure_ascii=False), []).append(catalog)
        if len(czech) > 1:
            text["czechByCatalog"] = {", ".join(names): json.loads(value) for value, names in czech.items()}
        result[area].append(text)
    return result


# MARK: - Writing a language into the catalogs

def unit(text):
    return {"stringUnit": {"state": "translated", "value": text}}


def variations(forms):
    return {"plural": {form: unit(text) for form, text in forms.items()}}


def catalog_entry(value, english):
    """The entry of a language in a catalog; `english` is the English one, which has the types of the arguments."""
    if isinstance(value, str):
        return unit(value)
    if "text" not in value:
        return {"variations": variations(value)}
    parts = {name: {**part, "variations": variations(value[name])} for name, part in english["substitutions"].items()}
    return {**unit(value["text"]), "substitutions": parts}


def insert(texts, code, entry):
    """`texts` with the entry of a language; the others keep their order, a new one goes before the first larger."""
    if code in texts:
        return {**texts, code: entry}
    result = {}
    for other, value in texts.items():
        if other > code and code not in result:
            result[code] = entry
        result[other] = value
    result.setdefault(code, entry)
    return result


def dump_catalog(data, original):
    """The text of a catalog in the style its file has: Xcode writes `"key" : value`, some files are without the space
    or without the last line break."""
    for separator in (": ", " : "):
        for end in ("\n", ""):
            if json.dumps(json.loads(original), ensure_ascii=False, indent=2, separators=(",", separator)) + end \
                    == original:
                return json.dumps(data, ensure_ascii=False, indent=2, separators=(",", separator)) + end
    raise ValueError("the file is not formatted as Xcode does it")


def written_catalog(original, name, all_languages):
    data = json.loads(original)
    for key, entry in data["strings"].items():
        if entry.get("shouldTranslate") is False:
            continue
        texts = entry.get("localizations", {})
        for language in all_languages:
            text = language.text(key, name)
            if text is not None:  # a text that no code uses has no translation
                texts = insert(texts, language.code, catalog_entry(text, texts.get("en")))
                entry["localizations"] = texts
    return dump_catalog(data, original)


def written_table(english, name, language):
    """A `.strings` file of a language: the English one, its comments and order, with the texts replaced."""
    def replace(match):
        return f'"{match.group(1)}" = "{escape_table(language.text(unescape(match.group(1)), name))}";'
    return TABLE_LINE.sub(replace, english)


def written_plurals(english, name, language):
    """A `.stringsdict` file of a language, in the form of the English one."""
    lines = ['<?xml version="1.0" encoding="UTF-8"?>',
             '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
             '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">', '<plist version="1.0">', "<dict>"]
    for key, entry in plistlib.loads(english).items():
        variable = plural_variable(key, entry)
        lines += [f"\t<key>{escape(key)}</key>", "\t<dict>", "\t\t<key>NSStringLocalizedFormatKey</key>",
                  f"\t\t<string>{escape(entry['NSStringLocalizedFormatKey'])}</string>",
                  f"\t\t<key>{variable}</key>", "\t\t<dict>"]
        settings = {form: text for form, text in entry[variable].items() if form.startswith("NSString")}
        for form, text in {**settings, **language.text(key, name)}.items():
            lines += [f"\t\t\t<key>{form}</key>", f"\t\t\t<string>{escape(text)}</string>"]
        lines += ["\t\t</dict>", "\t</dict>"]
    return "\n".join([*lines, "</dict>", "</plist>", ""])


def written_files(all_languages):
    """{path: text} of every catalog and table with the languages in it."""
    result = {}
    for name, path in CATALOGS.items():
        with open(os.path.join(ROOT, path), encoding="utf-8", newline="") as f:
            original = f.read()
        try:
            result[path] = written_catalog(original, name, all_languages)
        except ValueError as error:
            raise SystemExit(f"l10n: {path}: {error}") from None
    for name, path in TABLES.items():
        source = os.path.join(path, "en.lproj", "Localizable.strings")
        for language in all_languages:
            target = os.path.join(path, f"{language.code}.lproj", "Localizable.strings")
            with open(os.path.join(ROOT, source), encoding="utf-8", newline="") as f:
                result[target] = written_table(f.read(), name, language)
            if os.path.exists(os.path.join(ROOT, source + "dict")):
                with open(os.path.join(ROOT, source + "dict"), "rb") as f:
                    result[target + "dict"] = written_plurals(f.read(), name, language)
    return result


def outdated_files(language):
    """The catalogs and tables that differ from the translations of a language that is switched on."""
    result = []
    for path, text in written_files([language]).items():
        path_on_disk = os.path.join(ROOT, path)
        current = None
        if os.path.exists(path_on_disk):
            with open(path_on_disk, encoding="utf-8", newline="") as f:
                current = f.read()
        if current != text:
            result.append(f"{path}: differs from l10n/{language.code}, run scripts/l10n.py write {language.code}")
    return result


# MARK: - Commands

def export(arguments, items, sources):
    all_languages = [Language(code) for code in languages()]
    lists = work_lists(items, sources, all_languages)
    if arguments.language:
        have = Language(arguments.language).texts
        lists = {area: [text for text in texts if text["key"] not in have] for area, texts in lists.items()}
    for area, texts in lists.items():
        path = os.path.join(arguments.folder, area + ".json")
        write_if_changed(path, json.dumps(texts, ensure_ascii=False, indent=1) + "\n")
        words = sum(len(show(text["english"]).split()) for text in texts)
        print(f"{path}: {len(texts)} texts, {words} words")


def check(arguments, items, sources):
    known = languages()
    if missing := [code for code in arguments.codes if code not in known]:
        raise SystemExit(f"l10n: no folder l10n/{missing[0]}")
    all_languages = [Language(code) for code in known]
    errors = unknown_catalogs() + area_conflicts(all_languages)
    unused = unused_keys(items) if all_languages else set()  # not in the work lists, so nobody has to translate them
    for language in all_languages:
        if arguments.codes and language.code not in arguments.codes:
            continue
        found, missing = check_language(language, items, sources)
        needed = len(items) - len(unused.difference(language.texts))
        missing = [key for key in missing if key not in unused]
        switched_on = language.code in strings.LANGUAGES
        if arguments.strict or switched_on:
            found += [f"{language.code}: no translation of {key!r}" for key in missing]
        if switched_on and not found:
            found += outdated_files(language)
        errors += found
        print(f"l10n: {language.code}: {needed - len(missing)} of {needed} texts translated")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        raise SystemExit(f"l10n: {len(errors)} problems")
    print("l10n: ok")


def format_files(arguments, _items, _sources):
    language = Language(arguments.code)
    for name, entries in language.files().items():
        if os.path.exists(language.path(name)):
            language.write(name, entries)


def accept(arguments, items, sources):
    language = Language(arguments.code)
    if unknown := [key for key in arguments.keys if key not in language.texts]:
        raise SystemExit(f"l10n: {arguments.code} has no translation of {unknown[0]!r}")
    recorded = {key: text for entries in language.sources.values() for key, text in entries.items()}
    for area, entries in language.areas.items():
        source = {}
        for key in entries:
            item = base_item(key, items, sources)
            if item and item.english != item.key:
                source[key] = item.english if key in arguments.keys else recorded.get(key, item.english)
        name = os.path.join("source", area)
        if source or os.path.exists(language.path(name)):
            language.write(name, source)


def write(arguments, items, sources):
    all_languages = [Language(code) for code in arguments.codes]
    errors, unused = unknown_catalogs(), unused_keys(items)
    for language in all_languages:
        found, missing = check_language(language, items, sources)
        errors += found + [f"{language.code}: no translation of {key!r}" for key in missing if key not in unused]
    if errors:
        print("\n".join(errors), file=sys.stderr)
        raise SystemExit(f"l10n: {len(errors)} problems, nothing was written")
    changed = [path for path, text in written_files(all_languages).items()
               if write_if_changed(os.path.join(ROOT, path), text)]
    print("\n".join([*changed, f"l10n: {len(changed)} files changed"]))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(required=True)
    command = commands.add_parser("export")
    command.add_argument("folder")
    command.add_argument("--language")
    command.set_defaults(run=export)
    command = commands.add_parser("check")
    command.add_argument("--strict", action="store_true")
    command.add_argument("codes", nargs="*")
    command.set_defaults(run=check)
    command = commands.add_parser("format")
    command.add_argument("code")
    command.set_defaults(run=format_files)
    command = commands.add_parser("accept")
    command.add_argument("code")
    command.add_argument("keys", nargs="*")
    command.set_defaults(run=accept)
    command = commands.add_parser("write")
    command.add_argument("codes", nargs="+")
    command.set_defaults(run=write)
    arguments = parser.parse_args()
    sources = read_sources()
    arguments.run(arguments, items_of(sources), sources)


if __name__ == "__main__":
    main()
