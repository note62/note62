import CryptoKit
import Foundation
import Testing

@testable import PreviewKit

@Suite(.timeLimit(.minutes(3))) struct TextPatchTests {
    private func apply(_ patch: TextPatch, to old: String) -> String {
        let units = Array(old.utf16)
        let result = Array(units[..<patch.from]) + Array(patch.insert.utf16) + Array(units[patch.to...])
        return String(decoding: result, as: UTF16.self)
    }

    private func check(_ old: String, _ new: String, sourceLocation: SourceLocation = #_sourceLocation) {
        let patch = TextPatch.between(old: Array(old.utf16), new: Array(new.utf16))
        if old == new {
            #expect(patch == nil, sourceLocation: sourceLocation)
        } else if let patch {
            #expect(
                apply(patch, to: old) == new, "\(old.debugDescription) -> \(new.debugDescription)",
                sourceLocation: sourceLocation)
            #expect(patch.baseLength == old.utf16.count, sourceLocation: sourceLocation)
        } else {
            Issue.record("a patch was expected", sourceLocation: sourceLocation)
        }
    }

    @Test func describesTypingAsOneRange() throws {
        let patch = try #require(TextPatch.between(old: Array("abcdef".utf16), new: Array("abXYcdef".utf16)))
        #expect(patch == TextPatch(from: 2, to: 2, insert: "XY", baseLength: 6))
        let removal = try #require(TextPatch.between(old: Array("abcdef".utf16), new: Array("abef".utf16)))
        #expect(removal == TextPatch(from: 2, to: 4, insert: "", baseLength: 6))
        #expect(TextPatch.between(old: Array("same".utf16), new: Array("same".utf16)) == nil)
    }

    @Test func roundTripsEdgeCases() {
        for (old, new) in [
            ("", "a"), ("a", ""), ("abc", "abd"), ("aaa", "aa"), ("aa", "aaa"), ("abab", "ab"), ("x\r\ny", "x\ny"),
            ("čeština", "cestina"),
            ("a😀b", "a😁b"), ("😀", "😁"), ("a😀", "a"), ("😀😀", "😀"), ("x😀y", "x😀😀y"), ("é", "é"), ("a\u{0}b", "ab"),
        ] {
            check(old, new)
        }
    }

    @Test func neverCutsASurrogatePair() throws {
        // 😀 = D83D DE00, 😁 = D83D DE01: the common prefix ends between the two halves
        let patch = try #require(TextPatch.between(old: Array("a😀b".utf16), new: Array("a😁b".utf16)))
        #expect(patch.insert == "😁")  // valid UTF-16, no replacement characters
        #expect(!patch.insert.contains("\u{FFFD}"))
    }

    @Test func randomEditsRoundTrip() {
        var generator = SystemRandomNumberGenerator()
        let alphabet = Array("ab\n 😀é[]")
        for _ in 0..<2000 {
            var old = String(
                (0..<Int.random(in: 0...12, using: &generator)).map { _ in alphabet.randomElement(using: &generator)! })
            var new = old
            let units = Array(old.utf16)
            if !units.isEmpty, Bool.random() {
                let from = Int.random(in: 0..<units.count, using: &generator)
                let to = Int.random(in: from...units.count, using: &generator)
                new = String(decoding: Array(units[..<from]) + Array(units[to...]), as: UTF16.self)
            }
            new.insert(
                contentsOf: String(
                    (0..<Int.random(in: 0...3, using: &generator)).map { _ in alphabet.randomElement(using: &generator)!
                    }), at: new.startIndex)
            old += ""
            check(old, new)
        }
    }
}

@Suite(.timeLimit(.minutes(3))) struct PreviewThemeTests {
    @Test func acceptsPlainVariables() {
        let theme = PreviewTheme(
            css:
                "--n62-bg: #ffffff; --n62-fg: rgb(10, 20, 30);\n--n62-font: -apple-system, \"SF Pro Text\", sans-serif;"
        )
        #expect(theme.variables.count == 3)
        #expect(theme.variables["--n62-bg"] == "#ffffff")
        #expect(theme.variables["--n62-font"] == "-apple-system, \"SF Pro Text\", sans-serif")
        #expect(theme.rejected.isEmpty)
    }

    @Test func readsTheBlockThemeKitWrites() {
        let css = """
            :root {
              color-scheme: dark;
              --n62-accent: #6fb1ff;
              --n62-text-muted: rgba(255, 255, 255, 0.6);
              --n62-font-preview: ui-serif, "New York", Georgia, serif;
              --n62-highlight-weight: 700;
              --n62-opt-compact-lists: 1;
              --n62-opt-code-font: "Menlo";
            }
            """
        let theme = PreviewTheme(css: css)
        #expect(theme.variables.count == 6, "\(theme.variables) \(theme.rejected)")
        #expect(theme.rejected.isEmpty)
        #expect(theme.colorScheme == .dark)
        #expect(PreviewTheme(css: ":root { --n62-a: red; ").variables.isEmpty)
        #expect(PreviewTheme(css: "--n62-a: red").colorScheme == nil)
    }

    @Test func rejectsEverythingThatIsNotAPlainValue() {
        let css = [
            "color: red", "--bg: #fff", "--n62-x: url(note62://vault/a.png)", "--n62-x: URL (x)",
            "--n62-x: red !important", "--n62-x: </style>", "--n62-x: @import", "--n62-x: a\\b", "--n62-x:",
            "--n62-X: red", "no colon",
            "--n62-x: " + String(repeating: "a", count: 201), "--n62-x: env(safe-area-inset-top)",
            "--n62-x: expression(1)", "--n62-x: image-set(a 1x)",
        ].joined(separator: "; ")
        let theme = PreviewTheme(css: css)
        #expect(theme.variables.isEmpty, "\(theme.variables)")
        #expect(theme.rejected.count == 15, "\(theme.rejected.count)")
        #expect(PreviewTheme(css: "--n62-x: red } body { display: none").variables.isEmpty)
    }

    @Test func validatesADictionaryToo() {
        let theme = PreviewTheme(variables: ["--n62-accent": "#0a64d6", "--n62-evil": "red; x: y", "background": "red"])
        #expect(theme.variables == ["--n62-accent": "#0a64d6"])
        #expect(theme.rejected.count == 2)
    }
}

/// The bundled page is the one built from the sources in Web/: every file matches the manifest, and no file
/// is missing or added by hand. (`npm run bundle:check` in Web/ compares the manifest with the sources.)
@Suite(.timeLimit(.minutes(3))) struct BundleTests {
    @Test func bundleMatchesItsManifest() throws {
        let root = try #require(Bundle.module.resourceURL?.appendingPathComponent("web"))
        let manifestURL = root.appendingPathComponent("bundle-manifest.json")
        let manifest = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        let files = try #require(manifest["files"] as? [String: String])
        #expect(files.count > 50)
        #expect(files["index.html"] != nil && files["preview.js"] != nil && files["preview.css"] != nil)
        for (path, expected) in files {
            let data = try Data(contentsOf: root.appendingPathComponent(path))
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            #expect(digest == expected, "\(path)")
        }
        var present = Set<String>()
        let enumerator = try #require(
            FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        let rootPath = root.resolvingSymlinksInPath().path
        for case let url as URL in enumerator
        where (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            present.insert(String(url.resolvingSymlinksInPath().path.dropFirst(rootPath.count + 1)))
        }
        present.remove("bundle-manifest.json")
        #expect(present == Set(files.keys))
    }

    @Test func localisedStringsExistForEveryLabel() {
        let labels = PreviewLabels.localized()
        #expect(labels.count == 12 + 5 + 6 + 6 + 2 + 4 + 1 + 3 + 1 + 6 + 5 + 1)
        for (key, text) in labels {
            // an untranslated key would show as "callout.note"
            // (the locales of the page are identifiers, not a string of the catalog)
            let isIdentifier = key == "locale" || key == "pluralLocale"
            #expect(!text.isEmpty && (isIdentifier || !text.contains(".")), "\(key): \(text)")
        }
    }
}
