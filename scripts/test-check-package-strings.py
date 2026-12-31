#!/usr/bin/env python3
"""Tests of scripts/check-package-strings.py: `python3 scripts/test-check-package-strings.py`. No Xcode."""
import importlib.util
import os
import sys
import unittest
from unittest import mock

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location(
    "check", os.path.join(os.path.dirname(os.path.abspath(__file__)), "check-package-strings.py"))
check = importlib.util.module_from_spec(spec)
spec.loader.exec_module(check)

BOTH = {"Mac", "iOS"}


def keys(source):
    return [key for _, key, _ in check.find_texts(source)]


def entry(czech=True):
    return {"localizations": {"cs": {"stringUnit": {"value": "x"}}} if czech else {}}


class FindTextsTests(unittest.TestCase):
    def test_string_localized_with_interpolation_and_ternary(self):
        source = '''
        let a = String(localized: "Cannot open “\\(name ?? "")” (\\(count)).")
        let b = String(
            localized: flag ? "First" : "Second")
        let c = String(localized: "Comment", comment: "Not a key")
        '''
        self.assertEqual(keys(source), ["Cannot open “%” (%).", "First", "Second", "Comment"])

    def test_views_typed_bodies_and_notice_strips(self):
        source = '''
        var title: LocalizedStringKey {
            switch self { case .a: "Alpha"; case .b: "Beta \\(count)" }
        }
        static func more(_ count: Int) -> LocalizedStringKey { "and \\(count) more" }
        let view = Button("Cancel", role: .cancel) {}
        let strip = NoticeStrip.Action(title: "Show") {}
        let other = Image("not-a-key").tag("nor this")
        '''
        self.assertEqual(keys(source), ["Alpha", "Beta %", "and % more", "Cancel", "Show"])

    def test_verbatim_text_is_skipped_and_its_label_is_not(self):
        source = "let a = TextField(\"Name\", text: $name, prompt: Text(verbatim: \"Raycast\"))"
        self.assertEqual(keys(source), ["Name"])

    def test_multiline_literal(self):
        source = 'let a = Text(\n    """\n    One \\\n    line\n    """)\n'
        self.assertEqual(keys(source), ["One line"])

    def test_comments_module_bundle_and_texts_without_letters_are_skipped(self):
        source = '''
        // String(localized: "In a comment")
        /* Text("In a block /* nested */ comment") */
        let a = String(localized: "editor.label", bundle: .module)
        let b = Text("\\(count)")
        let c = "Text(\\"inside a string\\")"
        '''
        self.assertEqual(keys(source), [])

    def test_platform_conditions_select_the_app(self):
        source = '''
        #if os(macOS)
        let a = Text("this Mac")
        #else
        let a = Text("this device")
        #endif
        #if canImport(UIKit) && !canImport(AppKit)
        let b = Text("touch")
        #endif
        #if DEBUG
        let c = Text("both")
        #endif
        '''
        self.assertEqual(
            [(key, set(apps)) for _, key, apps in check.find_texts(source)],
            [("this Mac", {"Mac"}), ("this device", {"iOS"}), ("touch", {"iOS"}), ("both", BOTH)])


class TwoLanguages(unittest.TestCase):
    """The rules are tested with English and Czech, whatever languages the app has."""

    def setUp(self):
        patch = mock.patch.object(check, "LANGUAGES", ("en", "cs"))
        patch.start()
        self.addCleanup(patch.stop)


class ProblemsTests(TwoLanguages):
    texts = {"% of % (%)": {"Mac": "A.swift:1", "iOS": "A.swift:1"}, "Mac only": {"Mac": "B.swift:2"}}

    def test_missing_key_and_missing_czech_are_reported_per_app(self):
        catalogs = {"Mac": {"%1$lld of %2$lld (%@)": entry()}, "iOS": {"%lld of %lld (%@)": entry(czech=False)}}
        self.assertEqual(check.problems(self.texts, catalogs, {}), [
            "B.swift:2: no key in the Mac catalog: 'Mac only'",
            "A.swift:1: no translation (cs) in the iOS catalog: '% of % (%)'",
        ])

    def test_exception_silences_and_a_stale_one_fails(self):
        catalogs = {"Mac": {"%@ of %@ (%@)": entry()}}
        self.assertEqual(check.problems(self.texts, catalogs, {("Mac", "Mac only"): "reason"}), [])
        stale = check.problems(self.texts, catalogs, {("Mac", "Mac only"): "r", ("Mac", "Gone"): "r"})
        self.assertEqual(len(stale), 1)

    def test_every_language_but_the_source_is_asked_for(self):
        self.assertEqual(check.missing_languages(entry()), set())
        self.assertEqual(check.missing_languages(entry(czech=False)), {"cs"})
        self.assertEqual(check.missing_languages({"shouldTranslate": False}), set())


class LanguagesTests(TwoLanguages):
    def test_languages_are_those_the_app_has_not_the_prepared_ones(self):
        source = ('enum TextLanguage {\n    case english = "en"\n    case czech = "cs"\n    case german = "de"\n'
                  '    public static let allCases: [TextLanguage] = [.english, .czech]\n}\n')
        self.assertEqual(check.languages_of(source), ("en", "cs"))
        switched_on = source.replace(".czech]", ".czech, .german]")
        self.assertEqual(check.languages_of(switched_on), ("en", "cs", "de"))
        for unreadable in ["", source.replace('"en"', '"x"'), switched_on.replace(' = "de"', ""),
                           source.replace("allCases", "all")]:
            with self.assertRaises(SystemExit):
                check.languages_of(unreadable)

    def test_a_table_needs_every_language_with_the_same_keys(self):
        self.assertEqual(check.table_problems("T", {"en": {"a"}, "cs": {"a"}}), [])
        self.assertEqual(check.table_problems("T", {"en": {"a"}}), ["T: no table in cs"])
        self.assertEqual(check.table_problems("T", {"en": {"a", "b"}, "cs": {"a", "c"}}), [
            "T: no translation (cs): 'b'", "T: not in en, but in cs: 'c'"])

    def test_an_entry_that_no_source_uses_needs_every_language_too(self):
        strings = {"NSCameraUsageDescription": entry(czech=False), "ok": entry()}
        self.assertEqual(check.entry_problems("C", strings), ["C: no translation (cs): 'NSCameraUsageDescription'"])

    def test_a_number_with_a_plural_noun_needs_plural_forms(self):
        def english(text):
            return {"localizations": {"en": {"stringUnit": {"value": text}}}}

        plural = {"localizations": {"en": {"variations": {"plural": {}}}}}
        strings = {"%lld files were sent": {}, "own.key": english("Sent %1$lld large files"), "%lld notes": plural,
                   "%lld× a week": {}, "Files: %lld": {}, "%lld of %lld done": {}, "After %lld minutes": {}}
        self.assertEqual([problem.rpartition(": ")[2] for problem in check.plural_problems("C", strings)],
                         ["'%lld files were sent'", "'own.key'"])

    def test_the_catalogs_and_tables_of_the_repository_are_found(self):
        self.assertIn("Apps/Note62-iOS/InfoPlist.xcstrings", check.app_catalogs())
        tables = check.tables(os.path.join(check.ROOT, "Packages/PreviewKit"))
        self.assertTrue(tables)
        for languages in tables.values():
            self.assertTrue(languages["en"])


class SourcesTests(unittest.TestCase):
    def test_the_languages_of_the_app(self):
        self.assertEqual(check.LANGUAGES, ("en", "cs", "de", "es", "fr"))

    def test_texts_of_the_apps_are_looked_up_in_the_catalogs_of_their_targets(self):
        texts = check.collect_texts()
        self.assertIn("Mac", texts["When Note62 Starts hint"])
        self.assertNotIn("iOS", texts["When Note62 Starts hint"])
        targets = {target for places in texts.values() for target in places}
        self.assertEqual(targets, set(check.TARGETS))

    def test_every_source_of_a_target_exists_and_a_new_folder_is_reported(self):
        for _, catalog, sources in check.TARGETS.values():
            for path in [catalog, *sources]:
                self.assertTrue(os.path.exists(os.path.join(check.ROOT, path)), path)
        self.assertEqual(check.unknown_folders(["Apps/Note62-iOS", "Apps/Note62-DockTile"]), [])
        self.assertEqual(len(check.unknown_folders(["Apps/New"])), 1)


if __name__ == "__main__":
    unittest.main()
