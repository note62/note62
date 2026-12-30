#!/usr/bin/env python3
"""Tests of scripts/check-package-strings.py: `python3 scripts/test-check-package-strings.py`. No Xcode."""
import importlib.util
import os
import sys
import unittest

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


class ProblemsTests(unittest.TestCase):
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
        self.assertEqual(check.LANGUAGES, ("en", "cs"))
        self.assertEqual(check.missing_languages(entry()), set())
        self.assertEqual(check.missing_languages(entry(czech=False)), {"cs"})
        self.assertEqual(check.missing_languages({"shouldTranslate": False}), set())


class SourcesTests(unittest.TestCase):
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
