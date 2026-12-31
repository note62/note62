#!/usr/bin/env python3
"""Tests of scripts/l10n.py: `python3 scripts/test-l10n.py`. No Xcode."""
import contextlib
import importlib.util
import io
import json
import os
import plistlib
import sys
import tempfile
import types
import unittest
from unittest import mock

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location(
    "l10n", os.path.join(os.path.dirname(os.path.abspath(__file__)), "l10n.py"))
l10n = importlib.util.module_from_spec(spec)
spec.loader.exec_module(l10n)


def unit(text):
    return {"stringUnit": {"state": "translated", "value": text}}


def forms(**texts):
    return {"plural": {form: unit(text) for form, text in texts.items()}}


def two(first, second):
    """The entry of a text that counts two things."""
    return {**unit("%#@notes@ + %#@files@"), "substitutions": {
        "notes": {"argNum": 1, "formatSpecifier": "lld", "variations": first},
        "files": {"argNum": 2, "formatSpecifier": "lld", "variations": second}}}


MAC = {"sourceLanguage": "en", "strings": {
    "Zebra": {"localizations": {"cs": unit("Zebra"), "en": unit("Zebra")}},
    "%@": {"shouldTranslate": False},
    "%lld notes": {"extractionState": "manual", "localizations": {
        "cs": {"variations": forms(one="%lld p", few="%lld py", many="%lld p", other="%lld pp")},
        "en": {"variations": forms(one="%lld note", other="%lld notes")}}},
    "%lld notes and %lld files": {"localizations": {
        "cs": two(forms(one="%arg p", other="%arg pp"), forms(one="%arg s", other="%arg ss")),
        "en": two(forms(one="%arg note", other="%arg notes"), forms(one="%arg file", other="%arg files"))}},
    "Moved %@ to %@": {"localizations": {"cs": unit("%2$@: %1$@"), "en": unit("Moved %1$@ to %2$@")}},
    "Open": {"localizations": {"cs": unit("Otevřít")}},
    "Use Touch ID": {"localizations": {"cs": unit("Touch ID")}},
}, "version": "1.0"}
IOS = {"sourceLanguage": "en", "strings": {
    "Open": {"localizations": {"cs": unit("Otevřít"), "en": unit("Open")}},
    "Use Touch ID": {"localizations": {"cs": unit("Face ID"), "en": unit("Use Face ID")}},
}, "version": "1.0"}
ENGLISH_TABLE = '''"date.today" = "Today";
/* A comment
   with "quotes" = "x"; */
"date.quoted" = "The \\"%@\\" day\\nnext";
"slash.keywords.h1" = "title";
'''
ENGLISH_PLURALS = {"n.days": {"NSStringLocalizedFormatKey": "%#@n@", "n": {
    "NSStringFormatSpecTypeKey": "NSStringPluralRuleType", "NSStringFormatValueTypeKey": "lld",
    "one": "%lld day", "other": "<%lld days"}}}

GERMAN = {
    "%lld notes": {"one": "%lld Notiz", "other": "%lld Notizen"},
    "%lld notes and %lld files": {"text": "%#@notes@ und %#@files@", "notes": {"one": "%arg Notiz", "other": "%arg N"},
                                  "files": {"one": "%arg Datei", "other": "%arg D"}},
    "Moved %@ to %@": "%2$@ hat jetzt %1$@", "Open": "Öffnen", "Open@@iOS": "Offen", "Use Touch ID": "Touch ID",
    "Use Touch ID@@iOS": "Face ID", "Zebra": "Zebra", "date.quoted": "Der „%@“\n\"Tag\"", "date.today": "Heute",
    "n.days": {"one": "%lld Tag", "other": "<%lld Tage"}, "slash.keywords.h1": "",
}


class Repository(unittest.TestCase):
    """A small repository in a temporary folder with two catalogs and one string table."""

    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = folder.name
        for name, value in {"CATALOGS": {"Mac": "Apps/Mac.xcstrings", "iOS": "Apps/iOS.xcstrings"},
                            "TABLES": {"Kit": "Packages/Kit"}, "ROOT": self.root}.items():
            patch = mock.patch.object(l10n, name, value)
            patch.start()
            self.addCleanup(patch.stop)
        # German is a language that is not switched on here, whatever the app has.
        patch = mock.patch.object(l10n.strings, "LANGUAGES", ("en", "cs"))
        patch.start()
        self.addCleanup(patch.stop)
        self.unused = set()  # the small repository has no code to search
        patch = mock.patch.object(l10n, "unused_keys", lambda items: self.unused)
        patch.start()
        self.addCleanup(patch.stop)
        # Two styles of a catalog that are in the repository.
        self.put("Apps/Mac.xcstrings", json.dumps(MAC, ensure_ascii=False, indent=2) + "\n")
        self.put("Apps/iOS.xcstrings", json.dumps(IOS, ensure_ascii=False, indent=2, separators=(",", " : ")))
        self.put("Packages/Kit/en.lproj/Localizable.strings", ENGLISH_TABLE)
        self.put("Packages/Kit/en.lproj/Localizable.stringsdict", plistlib.dumps(ENGLISH_PLURALS).decode())

    def put(self, path, text):
        path = os.path.join(self.root, path)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)

    def get(self, path):
        with open(os.path.join(self.root, path), encoding="utf-8") as f:
            return f.read()

    def translate(self, code="de", texts=None, accept=True):
        """Writes a translation with every text in `app.json`."""
        self.put(f"l10n/{code}/app.json", l10n.render(GERMAN if texts is None else texts))
        if accept:
            self.run_command(l10n.accept, code=code, keys=[])

    def run_command(self, command, **arguments):
        sources = l10n.read_sources()
        output = io.StringIO()
        with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            try:
                command(types.SimpleNamespace(**arguments), l10n.items_of(sources), sources)
            except SystemExit as error:
                print(error)
                return output.getvalue(), False
        return output.getvalue(), True

    def check(self, code="de"):
        sources = l10n.read_sources()
        return l10n.check_language(l10n.Language(code), l10n.items_of(sources), sources)

    def assert_problem(self, texts, part):
        self.translate(texts={**GERMAN, **texts})
        errors, _ = self.check()
        self.assertEqual(len(errors), 1, errors)
        self.assertIn(part, errors[0])


class ItemTests(Repository):
    def test_items_have_english_czech_and_catalogs(self):
        items = l10n.items_of(l10n.read_sources())
        self.assertEqual(set(items), set(GERMAN) - {"Open@@iOS"})
        self.assertEqual(items["Open"], l10n.Item("Open", "Open", "Otevřít", ["Mac", "iOS"]))
        self.assertEqual(items["%lld notes"].english, {"one": "%lld note", "other": "%lld notes"})
        self.assertEqual(items["n.days"].english, {"one": "%lld day", "other": "<%lld days"})
        self.assertEqual(items["date.quoted"].english, 'The "%@" day\nnext')

    def test_other_english_in_a_catalog_is_an_item_of_its_own(self):
        items = l10n.items_of(l10n.read_sources())
        self.assertEqual(items["Use Touch ID"].catalogs, ["Mac"])
        self.assertEqual(items["Use Touch ID@@iOS"], l10n.Item("Use Touch ID@@iOS", "Use Face ID", "Face ID", ["iOS"]))


class CheckTests(Repository):
    def test_complete_language_has_no_problems(self):
        self.translate()
        self.assertEqual(self.check(), ([], []))

    def test_missing_key_is_not_an_error_but_is_listed(self):
        self.translate(texts={key: text for key, text in GERMAN.items() if key != "Zebra"})
        self.assertEqual(self.check(), ([], ["Zebra"]))
        self.assertTrue(self.run_command(l10n.check, codes=[], strict=False)[1])
        output, ok = self.run_command(l10n.check, codes=[], strict=True)
        self.assertFalse(ok)
        self.assertIn("no translation of 'Zebra'", output)

    def test_missing_key_of_a_switched_on_language_is_an_error(self):
        self.translate(texts={})
        with mock.patch.object(l10n.strings, "LANGUAGES", ("en", "cs", "de")):
            self.assertFalse(self.run_command(l10n.check, codes=[], strict=False)[1])

    def test_unused_text_is_not_missing(self):
        """The work lists leave it out, so a finished translation has no text for it."""
        self.translate(texts={key: text for key, text in GERMAN.items() if key != "Zebra"})
        self.unused = {"Zebra"}
        output, ok = self.run_command(l10n.check, codes=[], strict=True)
        self.assertTrue(ok, output)
        self.assertIn("10 of 10 texts translated", output)
        self.translate()
        self.assertIn("11 of 11 texts translated", self.run_command(l10n.check, codes=[], strict=True)[0])

    def test_unknown_key_and_unknown_exception(self):
        self.assert_problem({"Nowhere": "Nirgends"}, "no catalog has this key")
        self.assert_problem({"Zebra@@iOS": "Zebra"}, "no catalog has this key")

    def test_texts(self):
        self.assert_problem({"Zebra": " "}, "empty")
        self.assert_problem({"Zebra": "Zebra "}, "spaces")
        self.assert_problem({"Zebra": 3}, "not a text")
        self.assert_problem({"Zebra": {"one": "a", "other": "b"}}, "has plural forms")

    def test_placeholders(self):
        self.assert_problem({"Moved %@ to %@": "%@"}, "placeholders")
        self.assert_problem({"Moved %@ to %@": "%1$@ %1$@"}, "placeholders")
        self.assert_problem({"Moved %@ to %@": "%2$@ %@"}, "placeholders")
        self.assert_problem({"Moved %@ to %@": "%@ %@, 100 %"}, "percent")
        self.assert_problem({"Zebra": "Zebra %lld"}, "placeholders")
        self.assertEqual(l10n.text_problems("%@ nach %@", ["Moved %1$@ to %2$@"]), [])
        self.assertEqual(l10n.text_problems("Ajoute ${text}", ["Append ${note}"]) != [], True)
        self.assertEqual(l10n.text_problems("À 100 % de la taille", ["At 100% of the size"]), [])

    def test_plural_forms_of_the_language(self):
        self.assert_problem({"%lld notes": "%lld Notizen"}, "needs the plural forms one, other")
        self.assert_problem({"%lld notes": {"other": "%lld Notizen"}}, "instead of one, other")
        self.assert_problem({"%lld notes": {"one": "Eine Notiz", "other": "%lld Notizen"}}, "one: other placeholders")
        self.assert_problem({"%lld notes and %lld files": {"text": "%#@notes@"}}, "needs the parts")
        year = {"one": "a year ago", "other": "%lld years ago"}
        self.assertEqual(l10n.value_problems("k", {"one": "vor einem Jahr", "other": "vor %lld J."}, year,
                                             l10n.PLURAL_FORMS["de"]), [])
        self.assertIn("one, many, other", l10n.value_problems("k", {"one": "%lld", "other": "%lld"}, year,
                                                              l10n.PLURAL_FORMS["fr"])[0])

    def test_changed_english_text(self):
        self.translate()
        self.put("Packages/Kit/en.lproj/Localizable.strings", ENGLISH_TABLE.replace("Today", "This day"))
        errors, _ = self.check()
        self.assertEqual(len(errors), 1)
        self.assertIn("has changed from Today to This day", errors[0])
        self.run_command(l10n.accept, code="de", keys=[])
        self.assertEqual(len(self.check()[0]), 1, "accept without the key must not hide a changed text")
        self.run_command(l10n.accept, code="de", keys=["date.today"])
        self.assertEqual(self.check()[0], [])

    def test_english_text_that_is_not_recorded(self):
        self.translate(texts={"date.today": "Heute"}, accept=False)
        self.assertIn("not recorded", self.check()[0][0])
        self.translate(texts={"Zebra": "Zebra"})
        self.assertFalse(os.path.exists(os.path.join(self.root, "l10n/de/source")))

    def test_every_area_has_its_own_english_texts(self):
        """An area is checked and accepted alone; a text that moves to another area takes its English text along."""
        self.translate(texts={"date.today": "Heute"})
        self.assertEqual(self.get("l10n/de/source/app.json"), '{\n  "date.today": "Today"\n}\n')
        self.assertEqual(self.check()[0], [])
        self.put("l10n/de/tasks.json", l10n.render({"n.days": GERMAN["n.days"]}))
        self.assertIn("de/tasks.json: 'n.days': its English text is not recorded", self.check()[0][0])
        app = self.get("l10n/de/source/app.json")
        self.run_command(l10n.accept, code="de", keys=[])
        self.assertEqual(self.get("l10n/de/source/app.json"), app)
        self.assertEqual(self.check()[0], [])
        self.put("l10n/de/app.json", "{}\n")
        self.assertIn("de/source/app.json: 'date.today': has no translation in app.json", self.check()[0][0])
        self.put("l10n/de/tasks.json", l10n.render({"date.today": "Heute", "n.days": GERMAN["n.days"]}))
        self.put("Packages/Kit/en.lproj/Localizable.strings", ENGLISH_TABLE.replace("Today", "This day"))
        self.run_command(l10n.accept, code="de", keys=[])
        self.assertEqual(self.get("l10n/de/source/app.json"), "{}\n")
        self.assertIn("has changed from Today to This day", self.check()[0][0])

    def test_order_twice_and_areas(self):
        self.put("l10n/de/app.json", '{"Zebra": "Zebra", "Open": "Öffnen"}')
        self.assertIn("not sorted", self.check()[0][0])
        self.run_command(l10n.format_files, code="de")
        self.assertEqual(self.get("l10n/de/app.json"), '{\n  "Open": "Öffnen",\n  "Zebra": "Zebra"\n}\n')
        self.put("l10n/de/tasks.json", "{ }")
        self.assertIn("tasks.json: not sorted", self.check()[0][0])
        self.run_command(l10n.format_files, code="de")
        self.assertEqual(self.check()[0], [])
        self.assertFalse(os.path.exists(os.path.join(self.root, "l10n/de/notes.json")))
        self.put("l10n/de/sync.json", l10n.render({"Open": "Öffnen"}))
        self.assertIn("is in sync.json too", self.check()[0][0])
        self.put("l10n/fr/tasks.json", l10n.render({"Zebra": "Zèbre"}))
        self.assertIn("is in app.json in de",
                      l10n.area_conflicts([l10n.Language(code) for code in ("de", "fr")])[0])
        self.put("l10n/de/sync.json", '{"Open": "a", "Open": "b"}')
        with self.assertRaisesRegex(SystemExit, "twice"):
            l10n.Language("de")

    def test_unknown_language(self):
        self.put("l10n/xx/app.json", "{}\n")
        self.assertIn("PLURAL_FORMS", self.check("xx")[0][0])


class WriteTests(Repository):
    def write(self, *codes):
        return self.run_command(l10n.write, codes=list(codes))

    def test_writes_every_catalog_and_table_and_nothing_else(self):
        self.translate()
        before = {path: json.loads(self.get(path)) for path in l10n.CATALOGS.values()}
        output, ok = self.write("de")
        self.assertTrue(ok, output)
        mac = json.loads(self.get("Apps/Mac.xcstrings"))["strings"]
        self.assertEqual(mac["%lld notes"]["localizations"]["de"],
                         {"variations": forms(one="%lld Notiz", other="%lld Notizen")})
        self.assertEqual(mac["%lld notes and %lld files"]["localizations"]["de"]["substitutions"]["files"],
                         {"argNum": 2, "formatSpecifier": "lld", "variations": forms(one="%arg Datei", other="%arg D")})
        self.assertEqual(list(mac["Zebra"]["localizations"]), ["cs", "de", "en"])
        self.assertEqual(mac["%@"], {"shouldTranslate": False})
        ios = json.loads(self.get("Apps/iOS.xcstrings"))["strings"]
        self.assertEqual([mac["Open"]["localizations"]["de"], ios["Open"]["localizations"]["de"]],
                         [unit("Öffnen"), unit("Offen")])
        self.assertEqual(ios["Use Touch ID"]["localizations"]["de"], unit("Face ID"))
        self.assertTrue(self.get("Apps/iOS.xcstrings").startswith('{\n  "sourceLanguage" : "en"'))
        for path, original in before.items():
            now = json.loads(self.get(path))
            self.assertEqual(list(now["strings"]), list(original["strings"]))
            for entry in now["strings"].values():
                entry.get("localizations", {}).pop("de", None)
            self.assertEqual(now, original)

    def test_string_tables(self):
        self.translate()
        self.write("de")
        self.assertEqual(self.get("Packages/Kit/de.lproj/Localizable.strings"), '''"date.today" = "Heute";
/* A comment
   with "quotes" = "x"; */
"date.quoted" = "Der „%@“\\n\\"Tag\\"";
"slash.keywords.h1" = "";
''')
        plurals = plistlib.loads(self.get("Packages/Kit/de.lproj/Localizable.stringsdict").encode())
        self.assertEqual(plurals["n.days"]["n"]["other"], "<%lld Tage")
        self.assertEqual(plurals["n.days"]["n"]["NSStringFormatValueTypeKey"], "lld")
        self.assertEqual(l10n.read_table(os.path.join(self.root, "Packages/Kit"), "de"),
                         {key: GERMAN[key] for key in ("date.today", "date.quoted", "slash.keywords.h1", "n.days")})

    def test_writing_again_changes_nothing_and_a_new_text_replaces_the_old_one(self):
        self.translate()
        self.write("de")
        self.assertIn("0 files changed", self.write("de")[0])
        self.translate(texts={**GERMAN, "Zebra": "Tier"})
        self.assertEqual(self.write("de")[0], "Apps/Mac.xcstrings\nl10n: 1 files changed\n")

    def test_half_a_language_is_not_written(self):
        self.translate(texts={key: text for key, text in GERMAN.items() if key != "Zebra"})
        before = self.get("Apps/Mac.xcstrings")
        output, ok = self.write("de")
        self.assertFalse(ok)
        self.assertIn("nothing was written", output)
        self.assertEqual(self.get("Apps/Mac.xcstrings"), before)
        self.assertFalse(os.path.exists(os.path.join(self.root, "Packages/Kit/de.lproj")))

    def test_unused_text_without_a_translation_stays_as_it_is(self):
        self.translate(texts={key: text for key, text in GERMAN.items() if key != "Zebra"})
        self.unused = {"Zebra"}
        before = json.loads(self.get("Apps/Mac.xcstrings"))["strings"]["Zebra"]
        output, ok = self.write("de")
        self.assertTrue(ok, output)
        self.assertEqual(json.loads(self.get("Apps/Mac.xcstrings"))["strings"]["Zebra"], before)

    def test_switched_on_language_has_to_be_in_the_catalogs(self):
        self.translate()
        with mock.patch.object(l10n.strings, "LANGUAGES", ("en", "cs", "de")):
            output, ok = self.run_command(l10n.check, codes=[], strict=False)
            self.assertFalse(ok)
            self.assertIn("Apps/Mac.xcstrings: differs from l10n/de", output)
            self.write("de")
            self.assertTrue(self.run_command(l10n.check, codes=[], strict=False)[1])


class RealCatalogTests(unittest.TestCase):
    """The catalogs of the repository itself."""

    def test_every_catalog_is_known(self):
        self.assertEqual(l10n.unknown_catalogs(), [])

    def test_writing_the_czech_that_is_there_changes_no_catalog(self):
        """Every form of a text and every style of a file is read and written without a loss."""
        sources = l10n.read_sources()
        czech = types.SimpleNamespace(code="cs", text=lambda key, catalog: sources[catalog][key][1])
        for path, text in l10n.written_files([czech]).items():
            with self.subTest(path), open(os.path.join(l10n.ROOT, path), encoding="utf-8", newline="") as f:
                if path.endswith(".xcstrings"):
                    self.assertTrue(f.read() == text, "the text of the file changed")
        for name, path in l10n.TABLES.items():
            texts = l10n.read_table(os.path.join(l10n.ROOT, path), "cs")
            self.assertEqual(texts, {key: text for key, (_, text) in sources[name].items()})

    def test_every_text_is_in_one_area_or_unused(self):
        sources = l10n.read_sources()
        items = l10n.items_of(sources)
        with contextlib.redirect_stdout(io.StringIO()) as output:
            lists = l10n.work_lists(items, sources, [])
        keys = [text["key"] for texts in lists.values() for text in texts]
        self.assertEqual(len(keys), len(set(keys)))
        self.assertEqual(len(items) - len(keys), output.getvalue().count("no code uses"))
        self.assertTrue(all(lists.values()))


if __name__ == "__main__":
    unittest.main()
