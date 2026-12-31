import Foundation
import Testing

@testable import ThemeKit

/// A minimal valid theme with `extra` members inserted into the top-level object.
func themeJSON(
    id: String = "test", appearances: String = "[\"light\", \"dark\"]", extra: String = ""
) -> Data {
    let tail = extra.isEmpty ? "" : ", " + extra
    return Data(
        "{\"id\": \"\(id)\", \"name\": \"Test\", \"version\": \"1.0.0\", \"appearances\": \(appearances)\(tail)}".utf8)
}

func issues(_ data: Data) -> [ThemeIssue] {
    do {
        _ = try Theme(json: data)
        return []
    } catch {
        return error.issues
    }
}

func issues(extra: String, appearances: String = "[\"light\", \"dark\"]") -> [ThemeIssue] {
    issues(themeJSON(appearances: appearances, extra: extra))
}

func issues(_ json: String) -> [ThemeIssue] { issues(Data(json.utf8)) }

private func has(_ found: [ThemeIssue], path: String, containing text: String = "") -> Bool {
    found.contains { $0.path == path && (text.isEmpty || $0.message.contains(text)) }
}

@Test func minimalThemeIsValidAndFilledFromTheDefault() throws {
    let theme = try Theme(json: themeJSON())
    #expect(theme.id == "test")
    #expect(theme.appearances == [.light, .dark])
    for appearance in Appearance.allCases {
        #expect(theme.resolved(appearance) == Theme.note62.resolved(appearance))
    }
    #expect(theme.fonts == Theme.note62.fonts)
}

// MARK: - Header

@Test func rejectsInvalidJSONAndWrongRoot() {
    #expect(issues("").first?.message == "not valid JSON")
    #expect(issues("{").first?.message == "not valid JSON")
    #expect(issues("[]").first?.message.contains("expected a JSON object") == true)
    #expect(issues("null").first?.message.contains("expected a JSON object") == true)
}

@Test func rejectsTooLargeFile() {
    let big = Data(repeating: 0x20, count: ThemeParser.maxSize + 1)
    #expect(issues(big).first?.message.contains("too large") == true)
}

@Test func requiresIdNameVersionAndAppearances() {
    let found = issues("{}")
    for path in ["id", "name", "version", "appearances"] {
        #expect(has(found, path: path, containing: "missing"), "\(path)")
    }
}

@Test func validatesTheId() {
    for id in ["", "A", "a b", "a--b", "-a", "a-", "../x", "a/b", "ä", String(repeating: "a", count: 65)] {
        #expect(has(issues(themeJSON(id: id)), path: "id", containing: "not valid"), "\(id)")
    }
    for id in ["a", "nord-2", "high-contrast", String(repeating: "a", count: 64)] {
        #expect(issues(themeJSON(id: id)).isEmpty, "\(id)")
    }
}

@Test func validatesVersionNameAuthorAndSchemaVersion() {
    #expect(has(issues(##"{"id":"a","name":"A","version":"x","appearances":["light"]}"##), path: "version"))
    #expect(has(issues(##"{"id":"a","name":"A","version":"1.2.3.4","appearances":["light"]}"##), path: "version"))
    #expect(has(issues(##"{"id":"a","name":"","version":"1","appearances":["light"]}"##), path: "name"))
    #expect(has(issues(##"{"id":"a","name":5,"version":"1","appearances":["light"]}"##), path: "name"))
    #expect(has(issues(##"{"id":"a","name":"A","version":"1","author":3,"appearances":["light"]}"##), path: "author"))
    #expect(issues(##"{"schemaVersion":2,"id":"a","name":"A","version":"1","appearances":["light"]}"##).isEmpty)
    #expect(
        issues(##"{"schemaVersion":3,"id":"a","name":"A","version":"1","appearances":["light"]}"##)
            == [.needsNewerApp])
    #expect(
        has(
            issues(##"{"schemaVersion":"1","id":"a","name":"A","version":"1","appearances":["light"]}"##),
            path: "schemaVersion"))
    #expect(issues(##"{"schemaVersion":1,"id":"a","name":"A","version":"1.2","appearances":["light"]}"##).isEmpty)
}

@Test func validatesAppearances() {
    #expect(has(issues(extra: "", appearances: "[]"), path: "appearances"))
    #expect(has(issues(extra: "", appearances: "\"light\""), path: "appearances"))
    #expect(has(issues(extra: "", appearances: "[\"sepia\"]"), path: "appearances[0]"))
    #expect(
        has(issues(extra: "", appearances: "[\"light\", \"light\"]"), path: "appearances[1]", containing: "duplicate"))
    #expect(has(issues(extra: "", appearances: "[1]"), path: "appearances[0]"))
}

@Test func rejectsUnknownTopLevelKeys() {
    #expect(has(issues(extra: "\"colour\": 1"), path: "colour", containing: "unknown key"))
}

// MARK: - Tokens

@Test func rejectsUnknownTokensAndGroups() {
    let found = issues(extra: ##""tokens": {"dark": {"acent": "#000000", "tag": {"fgg": "#000000"}, "nope": {}}}"##)
    #expect(has(found, path: "tokens.dark.acent", containing: "unknown token"))
    #expect(has(found, path: "tokens.dark.tag.fgg", containing: "unknown token"))
    #expect(has(found, path: "tokens.dark.nope", containing: "unknown token"))
}

@Test func rejectsDottedKeys() {
    #expect(
        has(
            issues(extra: ##""tokens": {"dark": {"tag.fg": "#000000"}}"##), path: "tokens.dark.tag.fg",
            containing: "dotted"))
}

@Test func rejectsUnknownAndUndeclaredAppearancesInTokens() {
    #expect(has(issues(extra: ##""tokens": {"sepia": {}}"##), path: "tokens.sepia", containing: "unknown appearance"))
    let found = issues(extra: ##""tokens": {"dark": {"accent": "#000000"}}"##, appearances: "[\"light\"]")
    #expect(has(found, path: "tokens.dark", containing: "not listed"))
}

@Test func rejectsInvalidColors() {
    for value in ["\"#12\"", "\"#GG0000\"", "\"red\"", "\"\"", "\"#\"", "5", "true", "null", "[]"] {
        let found = issues(extra: "\"tokens\": {\"dark\": {\"accent\": \(value)}}")
        #expect(has(found, path: "tokens.dark.accent"), "\(value)")
    }
}

@Test func rejectsInvalidMixAndAlpha() {
    func problems(_ accent: String) -> [ThemeIssue] {
        issues(extra: "\"tokens\": {\"dark\": {\"accent\": \(accent)}}")
    }
    #expect(
        has(
            problems(##"{"mix": ["#000000", "#FFFFFF", 1.5]}"##), path: "tokens.dark.accent.mix[2]",
            containing: "out of range"))
    #expect(has(problems(##"{"mix": ["#000000", "#FFFFFF", -0.1]}"##), path: "tokens.dark.accent.mix[2]"))
    #expect(has(problems(##"{"mix": ["#000000", "#FFFFFF", "0.5"]}"##), path: "tokens.dark.accent.mix[2]"))
    #expect(has(problems(##"{"mix": ["#000000", "#FFFFFF"]}"##), path: "tokens.dark.accent.mix"))
    #expect(
        has(
            problems(##"{"mix": ["#00000", "#FFFFFF", 0.5]}"##), path: "tokens.dark.accent.mix[0]",
            containing: "invalid color"))
    #expect(
        has(
            problems(##"{"mix": ["#000000", "unknown", 0.5]}"##), path: "tokens.dark.accent.mix[1]",
            containing: "unknown reference"))
    #expect(has(problems(##"{"alpha": ["#000000", 2]}"##), path: "tokens.dark.accent.alpha[1]"))
    #expect(has(problems(##"{"alpha": ["#000000"]}"##), path: "tokens.dark.accent.alpha"))
    #expect(
        has(
            problems(##"{"alpha": ["#000000", 0.5], "mix": []}"##), path: "tokens.dark.accent",
            containing: "exactly one"))
    #expect(has(problems(##"{"blend": []}"##), path: "tokens.dark.accent.blend", containing: "unknown key"))
    #expect(has(problems("{}"), path: "tokens.dark.accent", containing: "exactly one"))
}

@Test func rejectsReferenceToAGroupAndWrongShapes() {
    #expect(
        has(issues(extra: ##""tokens": {"dark": {"accent": "tag"}}"##), path: "tokens.dark.accent", containing: "group")
    )
    #expect(
        has(
            issues(extra: ##""tokens": {"dark": {"tag": "#000000"}}"##), path: "tokens.dark.tag",
            containing: "expected an object"))
    #expect(
        has(issues(extra: ##""tokens": {"dark": {"highlight": {"bold": "yes"}}}"##), path: "tokens.dark.highlight.bold")
    )
    #expect(has(issues(extra: ##""tokens": {"dark": 5}"##), path: "tokens.dark"))
    #expect(has(issues(extra: ##""tokens": []"##), path: "tokens"))
    #expect(has(issues(extra: ##""tokens": {"dark": {"accent": "highlight.bold"}}"##), path: "tokens.dark.accent"))
}

@Test func rejectsTooDeeplyNestedExpressions() {
    var expression = "\"#000000\""
    for _ in 0..<20 { expression = "{\"alpha\": [\(expression), 0.5]}" }
    let found = issues(extra: "\"tokens\": {\"dark\": {\"accent\": \(expression)}}")
    #expect(found.contains { $0.message.contains("nested too deeply") })
}

@Test func acceptsExpressionsUpToTheLimit() {
    var expression = "\"#000000\""
    for _ in 0..<TokenParser.maxDepth { expression = "{\"alpha\": [\(expression), 0.5]}" }
    #expect(issues(extra: "\"tokens\": {\"dark\": {\"accent\": \(expression)}}").isEmpty)
}

@Test func reportsAllProblemsInStableOrder() {
    let json = themeJSON(extra: ##""tokens": {"dark": {"zzz": 1, "aaa": 2, "accent": "#12"}}"##)
    let first = issues(json)
    #expect(first.map(\.path) == ["tokens.dark.aaa", "tokens.dark.accent", "tokens.dark.zzz"])
    #expect(issues(json) == first)
}

@Test func limitsTheNumberOfIssues() {
    let tokens = (0..<200).map { "\"x\($0)\": 1" }.joined(separator: ",")
    let found = issues(extra: "\"tokens\": {\"dark\": {\(tokens)}}")
    #expect(found.count == ThemeValidationError.maxIssues)
}

// MARK: - Fonts

@Test func validatesFonts() throws {
    #expect(has(issues(extra: ##""fonts": {"ui": ""}"##), path: "fonts.ui"))
    #expect(has(issues(extra: ##""fonts": {"editor": 5}"##), path: "fonts.editor"))
    #expect(has(issues(extra: ##""fonts": {"mono": "x"}"##), path: "fonts.mono", containing: "unknown key"))
    #expect(has(issues(extra: ##""fonts": []"##), path: "fonts"))
    let theme = try Theme(json: themeJSON(extra: ##""fonts": {"preview": "Inter"}"##))
    #expect(theme.fonts.preview == "Inter")
    #expect(theme.fonts.ui == Theme.note62.fonts.ui)
}

// MARK: - Options

@Test func validatesOptions() {
    func problems(_ option: String) -> [ThemeIssue] { issues(extra: "\"options\": [\(option)]") }
    #expect(has(problems(##"{"id": "a", "label": "A", "type": "toggle"}"##), path: "options[0].default"))
    #expect(has(problems(##"{"id": "a", "label": "A", "type": "toggle", "default": 1}"##), path: "options[0].default"))
    #expect(has(problems(##"{"id": "1a", "label": "A", "type": "toggle", "default": true}"##), path: "options[0].id"))
    #expect(has(problems(##"{"id": "a", "label": "", "type": "toggle", "default": true}"##), path: "options[0].label"))
    #expect(has(problems(##"{"id": "a", "label": "A", "type": "dial", "default": 1}"##), path: "options[0].type"))
    #expect(
        has(
            problems(##"{"id": "a", "label": "A", "type": "toggle", "default": true, "min": 1}"##),
            path: "options[0].min"))
    #expect(
        has(
            problems(##"{"id": "a", "label": "A", "type": "slider", "min": 1, "max": 0, "default": 0}"##),
            path: "options[0].max"))
    #expect(
        has(
            problems(##"{"id": "a", "label": "A", "type": "slider", "min": 0, "max": 1, "default": 2}"##),
            path: "options[0].default"))
    #expect(
        has(
            problems(##"{"id": "a", "label": "A", "type": "slider", "min": 0, "max": 1, "step": 0, "default": 0}"##),
            path: "options[0].step"))
    #expect(
        has(problems(##"{"id": "a", "label": "A", "type": "color", "default": "blue"}"##), path: "options[0].default"))
    #expect(
        has(
            problems(##"{"id": "a", "label": "A", "type": "select", "choices": [], "default": "x"}"##),
            path: "options[0].choices"))
    #expect(
        has(
            problems(
                ##"{"id": "a", "label": "A", "type": "select", "choices": [{"id": "x", "label": "X"}], "default": "y"}"##
            ),
            path: "options[0].default"))
    #expect(
        has(
            problems(
                ##"{"id":"a","label":"A","type":"select","default":"x","choices":[{"id":"x","label":"X"},{"id":"x","label":"X"}]}"##
            ),
            path: "options[0].choices[1].id", containing: "duplicate"))
    #expect(
        has(problems(##"{"id": "a", "label": "A", "type": "folders", "default": [1]}"##), path: "options[0].default[0]")
    )
    let twice = ##"{"id": "a", "label": "A", "type": "toggle", "default": true}"##
    #expect(has(problems(twice + "," + twice), path: "options[1].id", containing: "duplicate"))
    #expect(has(issues(extra: ##""options": {}"##), path: "options"))
}

@Test func parsesAllOptionTypes() throws {
    let theme = try Theme(
        json: themeJSON(
            extra: """
                "options": [
                  {"id": "flag", "label": "Flag", "type": "toggle", "default": true},
                  {"id": "amount", "label": "Amount", "type": "slider", "min": 0, "max": 0.3, "step": 0.05, "default": 0.1},
                  {"id": "tint", "label": "Tint", "type": "color", "default": "#1f6feb"},
                  {"id": "mode", "label": "Mode", "type": "select",
                   "choices": [{"id": "a", "label": "A"}, {"id": "b", "label": "B"}], "default": "b"},
                  {"id": "dim", "label": "Dim", "type": "folders", "default": ["Archive"]}
                ]
                """))
    #expect(theme.options.map(\.id) == ["flag", "amount", "tint", "mode", "dim"])
    #expect(
        theme.effectiveOptions() == [
            "flag": .bool(true), "amount": .number(0.1), "tint": .string("#1F6FEB"), "mode": .string("b"),
            "dim": .strings(["Archive"]),
        ])
}

@Test func storedOptionValuesOverrideDefaultsAndBadOnesAreIgnored() throws {
    let theme = try Theme(
        json: themeJSON(
            extra: """
                "options": [
                  {"id": "tintedChrome", "label": "T", "type": "toggle", "default": false},
                  {"id": "chromeAmount", "label": "C", "type": "slider", "min": 0, "max": 0.3, "default": 0.1},
                  {"id": "headingRule", "label": "H", "type": "toggle", "default": true},
                  {"id": "other", "label": "O", "type": "folders", "default": []}
                ]
                """))
    let stored: [String: OptionValue] = [
        "tintedChrome": .bool(false), "chromeAmount": .number(9), "other": .strings(["A", "A", "", "B"]),
        "removedOption": .bool(true), "headingRule": .number(1),
    ]
    let values = theme.effectiveOptions(stored: stored)
    #expect(values["tintedChrome"] == .bool(false))
    #expect(values["chromeAmount"] == .number(0.3))  // clamped to the range
    #expect(values["other"] == .strings(["A", "B"]))
    #expect(values["headingRule"] == .bool(true))  // wrong type: default
    #expect(values["removedOption"] == nil)
    #expect(Set(values.keys) == Set(theme.options.map(\.id)))
}

@Test func boldAndDimmedFoldersAreNoOptionsOfATheme() throws {
    let theme = try Theme(
        json: themeJSON(
            extra: """
                "options": [
                  {"id": "boldFolders", "label": "B", "type": "toggle", "default": true},
                  {"id": "keep", "label": "K", "type": "toggle", "default": true},
                  {"id": "dimFolders", "label": "D", "type": "folders", "default": ["A"]}
                ]
                """))
    #expect(theme.options.map(\.id) == ["keep"])
    #expect(theme.effectiveOptions(stored: ["boldFolders": .bool(false)]).keys.sorted() == ["keep"])
}

@Test func optionValuesAreCodable() throws {
    let values: [String: OptionValue] = [
        "a": .bool(true), "b": .number(0.25), "c": .string("x"), "d": .strings(["p", "q"]),
    ]
    let data = try JSONEncoder().encode(values)
    #expect(try JSONDecoder().decode([String: OptionValue].self, from: data) == values)
}

// MARK: - Errors

@Test func errorDescriptionNamesThePath() {
    let error = ThemeValidationError(issues: [ThemeIssue(path: "tokens.dark.tag.bg", message: "invalid color")])
    #expect(error.description == "tokens.dark.tag.bg: invalid color")
    #expect(ThemeIssue(path: "", message: "oops").description == "oops")
}
