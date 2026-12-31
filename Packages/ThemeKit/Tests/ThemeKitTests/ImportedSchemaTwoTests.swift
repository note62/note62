import Foundation
import Testing

@testable import ThemeKit

// A theme of schema 2 is a file of somebody else (#1654): what is wrong in it ends in a message, never in a window
// that cannot be read.

private func importTheme(_ json: Data, css: String? = nil, folder: String = "harbor") throws -> LoadedTheme {
    let target = FileManager.default.temporaryDirectory.appendingPathComponent("themekit-two-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: target) }
    var entries = [ZipEntry(path: "\(folder)/theme.json", data: json)]
    if let css { entries.append(ZipEntry(path: "\(folder)/preview.css", data: Data(css.utf8))) }
    do {
        return try ThemePackage.import(data: try makeZip(entries), into: target)
    } catch {
        let left = try FileManager.default.contentsOfDirectory(atPath: target.path)
        #expect(left.isEmpty, "a refused theme leaves nothing behind")
        throw error
    }
}

private func json(_ extra: String, schema: Int = 2, id: String = "harbor", appearances: String = "light") -> Data {
    themeJSON(id: id, appearances: "[\"\(appearances)\"]", extra: "\"schemaVersion\": \(schema), \(extra)")
}

private func refusal(_ data: Data, css: String? = nil) -> ThemePackageError? {
    do {
        _ = try importTheme(data, css: css)
        return nil
    } catch {
        return error as? ThemePackageError
    }
}

private func colors(_ tokens: String, _ appearance: String = "light") -> String {
    "\"tokens\": {\"\(appearance)\": {\(tokens)}}"
}

// MARK: - Broken files

@Test(arguments: [
    (##""tokens": {"light": {"prominent": {"bgg": "#FFFFFF"}}}"##, "tokens.light.prominent.bgg: unknown token"),
    (##""tokens": {"light": {"card": {"bg": 5}}}"##, "tokens.light.card.bg: "),
    (##""tokens": {"light": {"card": "#FFFFFF"}}"##, "tokens.light.card: expected an object"),
    (##""tokens": {"light": {"card": {"bg": "url(x)"}}}"##, "tokens.light.card.bg: "),
    (##""tokens": {"light": {"card": {"bg": "field.bg"}, "field": {"bg": "card.bg"}}}"##, "cyclic reference"),
    (#""style": {"ribbon": {"width": 1e300}}"#, "style.ribbon.width: expected 64 to 120"),
    (#""style": {"rowHeight": -24}"#, "style.rowHeight: expected 22 to 28"),
    (#""style": {"hidden": ["search"]}"#, "style.hidden: unknown key"),
    (#""style": [1]"#, "style: expected an object, found an array"),
    (#""fonts": {"ui": 5}"#, "fonts.ui: "),
    (#""future": true"#, "future: unknown key"),
    (
        #""options": [{"id": "a", "label": "A", "type": "toggle", "default": true}, "#
            + #"{"id": "a", "label": "B", "type": "toggle", "default": true}]"#, "options[1].id: duplicate option id"
    ),
])
func aBrokenThemeOfSchemaTwoIsRefusedWithThePlace(extra: String, message: String) {
    let text = refusal(json(extra))?.description ?? "accepted"
    #expect(text.contains(message), "\(text)")
}

@Test func aHugeOrDeeplyNestedThemeOfSchemaTwoIsRefused() {
    let huge = "\"name2\": \"" + String(repeating: "ab ", count: 90 * 1024) + "\""
    #expect(refusal(json(huge)) == .fileTooLarge("harbor/theme.json"))
    for depth in [9, 5000] {
        let mix = String(repeating: "{\"alpha\": [", count: depth) + "\"accent\""
        let nested = mix + String(repeating: ", 1]}", count: depth)
        guard case .invalidTheme? = refusal(json(colors("\"card\": {\"bg\": \(nested)}"))) else {
            Issue.record("\(depth) levels were accepted")
            continue
        }
    }
}

@Test func theIdOfABuiltInThemeIsRefusedInSchemaTwo() {
    for theme in Theme.builtIn {
        #expect(throws: ThemePackageError.reservedID(theme.id)) {
            try importTheme(json("\"style\": {}", id: theme.id), folder: theme.id)
        }
    }
}

/// The rule of the CSS is stricter from schema 2 on; a theme of schema 1 goes on without its CSS.
@Test func aThemeOfSchemaTwoWithCSSFromOutsideIsRefused() throws {
    let css = "h1 { color: red }\nh2 { background: url(https://example.com/a.png) }"
    let text = try #require(refusal(json("\"style\": {}"), css: css)).description
    #expect(text.contains("line 2") || text.contains("2"), "\(text)")
    #expect(text.contains("https://example.com/a.png"))
    let first = try importTheme(themeJSON(id: "harbor"), css: css)
    #expect(first.previewCSS == nil && first.previewCSSProblem != nil)
    #expect(try importTheme(json("\"style\": {}"), css: "h1 { color: red }").previewCSS == "h1 { color: red }")
}

// MARK: - Text that cannot be read

private let gray = ##""background": "#FFFFFF", "chrome": "#FFFFFF", "textMuted": "#555555""##

@Test func textThatCannotBeReadIsRefusedInBothAppearances() throws {
    let light = try #require(refusal(json(colors(gray + ##", "text": "#BBBBBB""##)))).description
    let expected = "tokens.light.text: text #BBBBBB cannot be read on background #FFFFFF (contrast 1.9 : 1"
    #expect(light.contains(expected), "\(light)")
    let dark = ##""background": "#101010", "chrome": "#101010", "text": "#303030", "textMuted": "#AAAAAA""##
    let night = try #require(refusal(json(colors(dark, "dark"), appearances: "dark"))).description
    #expect(night.contains("tokens.dark.text: text #303030 cannot be read on background #101010"), "\(night)")
    // As it is drawn: black at 20 % is a pale gray.
    let faint = try #require(refusal(json(colors(gray + ##", "text": "#00000033""##)))).description
    #expect(faint.contains("tokens.light.text"), "\(faint)")
}

/// The icons of the window have the muted color: with the color of the page they would be gone.
@Test func iconsThatCannotBeSeenAreRefused() throws {
    let hidden = ##""background": "#FFFFFF", "chrome": "#EEEEEE", "text": "#111111", "textMuted": "#EEEEEE""##
    let text = try #require(refusal(json(colors(hidden)))).description
    #expect(text.contains("tokens.light.textMuted: textMuted #EEEEEE cannot be read on"), "\(text)")
}

/// The accent and the outline of a check box may be quiet, but not gone.
@Test func controlsInTheColorOfThePageAreRefused() throws {
    let page = gray + ##", "text": "#111111""##
    for token in ["\"accent\": \"COLOR\"", "\"syntax\": {\"marker\": \"COLOR\"}"] {
        func theme(_ color: String) -> Data {
            json(colors(page + ", " + token.replacingOccurrences(of: "COLOR", with: color)))
        }
        #expect(refusal(theme("#FDFDFD"))?.description.contains("at least 1.5 : 1") == true, "\(token)")
        #expect(refusal(theme("#BBBBBB")) == nil, "\(token)")
    }
}

private let darkFrame = ##""background": "#FFFFFF", "chrome": "#222222", "text": "#111111", "textMuted": "#777777""##

@Test func theFrameCountsOnlyWhereTheThemeLeavesAPartToIt() throws {
    let text = try #require(refusal(json(colors(darkFrame)))).description
    #expect(text.contains("text #111111 cannot be read on chrome #222222"), "\(text)")
    let parts = ["rail", "sidebar", "tabBar", "inspector", "statusBar"]
    let colored = parts.map { "\"\($0)\": {\"bg\": \"#222222\"}" }
    #expect(refusal(json(colors(([darkFrame] + colored).joined(separator: ", ")))) == nil)
    #expect(refusal(json(colors(([darkFrame] + colored.dropLast()).joined(separator: ", ")))) != nil)
}

/// The frame is measured as the theme comes, with the accent its own options mix in.
@Test func theTintOfTheFrameIsMeasured() {
    func option(_ amount: Double) -> String {
        #""options": [{"id": "tintedChrome", "label": "T", "type": "toggle", "default": true}, "#
            + "{\"id\": \"chromeAmount\", \"label\": \"A\", \"type\": \"slider\", \"min\": 0, \"max\": 1, "
            + "\"default\": \(amount)}], "
    }
    let tokens = colors(gray + ##", "text": "#333333", "accent": "#222222""##)
    #expect(refusal(json(option(0.05) + tokens)) == nil)
    #expect(refusal(json(option(0.9) + tokens))?.description.contains("on chrome") == true)
}

@Test func quietTextIsAWarningAndSchemaOneIsAsBefore() throws {
    // 3.5 : 1: over the limit, under AA.
    let quiet = try importTheme(json(colors(gray + ##", "text": "#888888""##)))
    let report = try #require(quiet.theme.resolved(.light)).importReport()
    #expect(report.contains { !$0.passes && $0.pair.foreground == .text })
    let first = try importTheme(json(colors(gray + ##", "text": "#BBBBBB""##), schema: 1))
    #expect(first.theme.resolved(.light)?[.text].hex == "#BBBBBB")
}

// MARK: - The report of an import

@Test func theReportOfAnImportHasTheNewPairsTheThemeSets() throws {
    let plain = try importTheme(json("\"style\": {}")).theme
    let tokens = try #require(plain.resolved(.light))
    #expect(tokens.importReport().map(\.pair) == ContrastPair.standard)
    let set = try importTheme(json(colors(##""prominent": {"bg": "#FFFFFF", "fg": "#EEEEEE"}"##))).theme
    let failed = try #require(set.resolved(.light)).importReport().filter { !$0.passes }
    #expect(failed.contains { $0.pair.foreground == .prominentFG && $0.pair.background == .prominentBG })
}

// MARK: - Messages

@Test func theMessagesOfAnImportHaveEveryLanguage() throws {
    let newer = try #require(refusal(json("\"future\": 1", schema: 3)))
    let key = try #require(refusal(json("\"style\": {}", schema: 1)))
    let text = try #require(refusal(json(colors(gray + ##", "text": "#BBBBBB""##))))
    let css = try #require(refusal(json("\"style\": {}"), css: "@import \"a.css\";"))
    for error in [newer, key, text, css] {
        let messages = ["en", "cs", "de", "es", "fr"].map { error.localizedDescription(languages: [$0]) }
        #expect(Set(messages).count == 5, "\(messages)")
        #expect(messages.allSatisfy { !$0.contains("theme.issue") && !$0.contains("%") }, "\(messages)")
    }
    // The theme may be all right: one sentence, and nothing for its author.
    #expect(newer.localizedDescription(languages: ["en"]) == "This theme needs a newer version of Note62.")
    #expect(
        key.localizedDescription(languages: ["cs"]).split(separator: "\n") == [
            "Téma v archivu nejde použít.", "Následující řádky jsou pro autora tématu:",
            #"style: "style" potřebuje "schemaVersion": 2"#,
        ])
}

// MARK: - The documentation

private func documentation() throws -> String {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { root.deleteLastPathComponent() }
    return try String(contentsOf: root.appendingPathComponent("docs/14-temata.md"), encoding: .utf8)
}

/// The block of code after `marker`.
private func example(_ marker: String, in text: String) throws -> String {
    let after = try #require(text.range(of: "<!-- example: \(marker) -->")).upperBound
    let parts = text[after...].components(separatedBy: "```")
    return try #require(parts.count > 2 ? parts[1].drop { $0 != "\n" }.dropFirst() : nil).description
}

/// The example is the whole format: a key that is added has to be added to it.
@Test func theExampleOfTheDocumentationIsImportedAndShowsEveryKey() throws {
    let docs = try documentation()
    let source = Data(try example("harbor/theme.json", in: docs).utf8)
    let css = try example("harbor/preview.css", in: docs)
    let loaded = try importTheme(source, css: css)
    #expect(loaded.previewCSS == css && loaded.theme.schemaVersion == Theme.supportedSchemaVersion)
    for appearance in Appearance.allCases {
        let failed = try #require(loaded.theme.resolved(appearance)).importReport().filter { !$0.passes }
        let names = failed.map { "\($0.pair.foreground.rawValue) on \($0.pair.background.rawValue): \($0.ratio)" }
        #expect(names.isEmpty, "\(appearance)")
    }
    guard case .object(let root) = try JSONDecoder().decode(JSONValue.self, from: source),
        case .object(let tokens)? = root["tokens"], let light = tokens["light"], let style = root["style"]
    else {
        Issue.record("the example has no tokens or no style")
        return
    }
    func paths(_ value: JSONValue, _ prefix: String = "") -> Set<String> {
        guard case .object(let object) = value, object["mix"] == nil, object["alpha"] == nil else { return [prefix] }
        return object.reduce(into: []) {
            $0.formUnion(paths($1.value, prefix.isEmpty ? $1.key : prefix + "." + $1.key))
        }
    }
    #expect(paths(light) == Set(ColorToken.allCases.map(\.rawValue) + [ColorToken.highlightBoldPath]))
    #expect(
        paths(style)
            == Set(styleChoices.keys).union(["ribbon.width", "ribbon.labelSize", "ribbon.iconSize", "rowHeight"]))
    let topLevel: Set = [
        "schemaVersion", "id", "name", "version", "author", "appearances", "tokens", "fonts", "options", "style",
    ]
    #expect(Set(root.keys) == topLevel)
}

private let styleChoices: [String: [String]] = [
    "ribbon.item": ThemeStyle.RibbonItem.allCases.map(\.rawValue),
    "toolbar.from": ThemeStyle.ToolbarStart.allCases.map(\.rawValue),
    "statusBar": ThemeStyle.StatusBar.allCases.map(\.rawValue),
    "selection": ThemeStyle.Selection.allCases.map(\.rawValue), "tab": ThemeStyle.Tab.allCases.map(\.rawValue),
    "corners": ThemeStyle.Corners.allCases.map(\.rawValue), "lines": ThemeStyle.Lines.allCases.map(\.rawValue),
    "button": ThemeStyle.Button.allCases.map(\.rawValue),
    "newButton": ThemeStyle.NewButton.allCases.map(\.rawValue),
    "chips": ThemeStyle.Chips.allCases.map(\.rawValue), "callout": ThemeStyle.Callout.allCases.map(\.rawValue),
    "iconLines": ThemeStyle.IconLines.allCases.map(\.rawValue),
]

/// Every token and every key of `style` is in a table of the documentation, with its values.
@Test func theTablesOfTheDocumentationNameEveryKey() throws {
    let rows = try documentation().split(separator: "\n").map { $0.drop { $0 == " " } }.filter { $0.hasPrefix("| `") }
    for token in ColorToken.allCases.map(\.rawValue) + [ColorToken.highlightBoldPath] {
        let parts = token.split(separator: ".")
        let group = parts.dropLast().joined(separator: ".")
        let found = rows.contains {
            let cells = $0.split(separator: "|")
            return cells[0].contains("`\(token)`")
                || (!group.isEmpty && cells[0].contains("`\(group)`")
                    && cells[1].contains("`\(parts[parts.count - 1])`"))
        }
        #expect(found, "\(token) is in no table")
    }
    for (key, words) in styleChoices {
        let row = rows.first { $0.hasPrefix("| `\(key)` | ") && words.allSatisfy($0.contains) }
        #expect(row != nil, "\(key) is not described with \(words)")
    }
}
