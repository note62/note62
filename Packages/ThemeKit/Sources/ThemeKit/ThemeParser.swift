import Foundation

/// Reads and validates `theme.json`.
enum ThemeParser {
    typealias TokenSets = [Appearance: TokenSet]
    /// The maximum size of a `theme.json`.
    static let maxSize = 256 * 1024
    private static let topLevelKeys: Set<String> = [
        "schemaVersion", "id", "name", "version", "author", "appearances", "tokens", "fonts", "options", styleKey,
    ]
    /// The key of schema 2 (``ThemeStyle``).
    private static let styleKey = "style"
    private static let idCharacters = Set("abcdefghijklmnopqrstuvwxyz0123456789-")

    /// - Parameter base: the theme that supplies missing tokens and fonts. `nil` for the default theme itself,
    ///   which must then be complete.
    static func parse(_ data: Data, base: Theme?) throws(ThemeValidationError) -> Theme {
        guard data.count <= maxSize else {
            throw ThemeValidationError(message: "theme.json is too large (at most \(maxSize / 1024) KiB)")
        }
        let root: JSONValue
        do {
            root = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw ThemeValidationError(message: "not valid JSON")
        }
        guard case .object(let object) = root else {
            throw ThemeValidationError(message: "expected a JSON object, found \(root.kind)")
        }
        var issues = IssueCollector()
        let schema = try parseSchema(object["schemaVersion"], issues: &issues)
        let header = parseHeader(object, issues: &issues)
        let appearances = parseAppearances(object["appearances"], issues: &issues)
        let own = parseTokens(
            object["tokens"], declared: appearances, with: TokenParser(schema: schema), issues: &issues)
        let fonts = parseFonts(object["fonts"], base: base?.fonts, issues: &issues)
        var options: [ThemeOption] = []
        if let value = object["options"] { options = ThemeOptionParser.parse(value, path: "options", issues: &issues) }
        var style = ThemeStyle.standard
        if let value = object[styleKey] {
            style = ThemeStyleParser.parse(value, path: styleKey, issues: &issues)
            // It would work here and fail in an older app, which does not know the key, without a reason.
            if schema < 2 { issues.add(.needsSchema2(styleKey, path: styleKey)) }
        }
        reportUnknownKeys(object, allowed: topLevelKeys, path: "", issues: &issues)
        try issues.throwIfNeeded()

        var merged: [Appearance: TokenSet] = [:]
        var resolved: [Appearance: ResolvedTokens] = [:]
        for appearance in appearances {
            let set = merge(own[appearance] ?? TokenSet(), over: base?.tokens[appearance])
            merged[appearance] = set
            var resolver = TokenResolver(
                expressions: set.colors, pathPrefix: "tokens." + appearance.rawValue, appearance: appearance)
            if let colors = resolver.resolveAll() {
                let tokens = ResolvedTokens(
                    appearance: appearance, colors: colors, highlightBold: set.highlightBold ?? false,
                    gradientAreas: resolver.gradientAreas, own: resolver.ownSchema2, style: style)
                resolved[appearance] = tokens
                if schema >= 2 {
                    let frame = chrome(tokens, options: options)
                    for issue in unreadableText(tokens, chrome: frame, set: Set(set.colors.keys)) { issues.add(issue) }
                }
            } else {
                for issue in resolver.issues.issues { issues.add(issue.path, issue.message) }
            }
        }
        if base == nil, merged.keys.count != Appearance.allCases.count {
            issues.add("appearances", "the default theme must define light and dark")
        }
        try issues.throwIfNeeded()
        return Theme(
            id: header.id, name: header.name, version: header.version, author: header.author, appearances: appearances,
            fonts: fonts, options: options, tokens: merged, resolved: resolved, style: style,
            schemaVersion: schema)
    }

    /// The version of the schema (1 without the key). It is read first: a theme for a newer app is refused with this
    /// one reason, not with every key this version does not know.
    private static func parseSchema(_ value: JSONValue?, issues: inout Issues) throws(ThemeValidationError) -> Int {
        let latest = Theme.supportedSchemaVersion
        guard let value else { return 1 }
        if case .number(let number) = value {
            if let version = Int(exactly: number), (1...latest).contains(version) { return version }
            if number > Double(latest) {
                throw ThemeValidationError(issues: [.needsNewerApp])
            }
        }
        issues.add("schemaVersion", "unsupported schema version (this version reads \(latest))")
        return 1
    }

    /// What the page and the frame are drawn with, and its least contrast in a theme of schema 2: the text and the
    /// icons have to read (known quiet palettes are a little over 3 : 1), the accent (buttons, links) and the markers
    /// (the outlines of check boxes, chevrons) have to be seen, like the lines of the window.
    private static let leastContrast: [(token: ColorToken, minimum: Double)] = [
        (.text, Contrast.aaLargeText), (.textMuted, Contrast.aaLargeText), (.accent, 1.5), (.syntaxMarker, 1.5),
    ]

    /// The colors of `leastContrast` that miss it: on the page, or on the frame in a part of the window the theme does
    /// not color. In a part it colors itself the app chooses colors that read (docs/14).
    private static func unreadableText(
        _ tokens: ResolvedTokens, chrome: RGBA, set: Set<ColorToken>
    ) -> [ThemeIssue] {
        let page = tokens[.background].withAlpha(1)
        var grounds = [(token: ColorToken.background, color: page)]
        if WindowArea.allCases.contains(where: { $0.showsChrome && set.isDisjoint(with: $0.ownTokens) }) {
            grounds.append((.chrome, chrome.composited(over: page)))
        }
        return leastContrast.compactMap { token, minimum in
            for ground in grounds {
                let ratio = Contrast.ratio(tokens[token].composited(over: ground.color), ground.color)
                if ratio < minimum {
                    return .unreadable(token, tokens[token], on: ground, ratio: (ratio, minimum), in: tokens.appearance)
                }
            }
            return nil
        }
    }

    /// The frame as the theme comes, with its tint (the options `tintedChrome` and `chromeAmount`).
    private static func chrome(_ tokens: ResolvedTokens, options: [ThemeOption]) -> RGBA {
        func value(_ id: String) -> OptionValue? { options.first { $0.id == id }?.defaultValue }
        return tokens.chrome(tinted: value("tintedChrome"), amount: value("chromeAmount"))
    }

    private static func merge(_ own: TokenSet, over base: TokenSet?) -> TokenSet {
        guard let base else { return own }
        var merged = base
        merged.colors.merge(own.colors) { _, new in new }
        if let bold = own.highlightBold { merged.highlightBold = bold }
        return merged
    }

    private struct Header {
        var id = ""
        var name = ""
        var version = ""
        var author: String?
    }

    private static func parseHeader(_ object: JSONObject, issues: inout Issues) -> Header {
        var header = Header()
        if let id = requiredString(object["id"], path: "id", issues: &issues) {
            header.id = id
            if !isValidID(id) {
                issues.add(
                    "id", "\(quoted(id)) is not valid (lowercase letters, digits and single hyphens, at most 64)")
            }
        }
        if let name = requiredString(object["name"], path: "name", issues: &issues) {
            header.name = name
            if name.isEmpty || name.count > 100 || hasControlCharacters(name) {
                issues.add("name", "expected 1 to 100 characters without control characters")
            }
        }
        if let version = requiredString(object["version"], path: "version", issues: &issues) {
            header.version = version
            if !isVersion(version) { issues.add("version", "\(quoted(version)) is not a version (1.0.0)") }
        }
        if let author = object["author"] {
            if case .string(let text) = author, text.count <= 200, !hasControlCharacters(text) {
                header.author = text
            } else {
                issues.add("author", "expected a string of at most 200 characters")
            }
        }
        return header
    }

    private static func requiredString(_ value: JSONValue?, path: String, issues: inout Issues) -> String? {
        switch value {
        case .string(let text)?:
            return text
        case nil:
            issues.add(path, "missing")
            return nil
        case let other?:
            issues.add(path, "expected a string, found \(other.kind)")
            return nil
        }
    }

    private static func isValidID(_ id: String) -> Bool {
        let wellFormed = !id.isEmpty && id.count <= 64 && id.allSatisfy { idCharacters.contains($0) }
        return wellFormed && !id.hasPrefix("-") && !id.hasSuffix("-") && !id.contains("--")
    }

    private static func hasControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    /// `1`, `1.2` or `1.2.3`, numbers of at most 6 digits.
    private static func isVersion(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return (1...3).contains(parts.count)
            && parts.allSatisfy { !$0.isEmpty && $0.count <= 6 && $0.allSatisfy { ("0"..."9").contains($0) } }
    }

    private static func parseAppearances(_ value: JSONValue?, issues: inout Issues) -> [Appearance] {
        guard let value else {
            issues.add("appearances", "missing (\"light\", \"dark\" or both)")
            return []
        }
        guard case .array(let items) = value, !items.isEmpty else {
            issues.add("appearances", "expected a non-empty array of \"light\" and \"dark\"")
            return []
        }
        var found = Set<Appearance>()
        for (index, item) in items.enumerated() {
            guard case .string(let text) = item, let appearance = Appearance(rawValue: text) else {
                issues.add("appearances[\(index)]", "expected \"light\" or \"dark\"")
                continue
            }
            if !found.insert(appearance).inserted { issues.add("appearances[\(index)]", "duplicate appearance") }
        }
        return Appearance.allCases.filter { found.contains($0) }
    }

    private static func parseTokens(
        _ value: JSONValue?, declared: [Appearance], with parser: TokenParser, issues: inout Issues
    ) -> TokenSets {
        guard let value else { return [:] }
        guard case .object(let object) = value else {
            issues.add("tokens", "expected an object, found \(value.kind)")
            return [:]
        }
        var sets: [Appearance: TokenSet] = [:]
        for key in object.keys.sorted() {
            guard let appearance = Appearance(rawValue: key), let inner = object[key] else {
                issues.add("tokens." + key, "unknown appearance (light or dark)")
                continue
            }
            guard declared.contains(appearance) else {
                issues.add("tokens." + key, "the appearance is not listed in appearances")
                continue
            }
            sets[appearance] = parser.parseSet(inner, path: "tokens." + key, issues: &issues)
        }
        return sets
    }

    private static func parseFonts(_ value: JSONValue?, base: ThemeFonts?, issues: inout Issues) -> ThemeFonts {
        var fonts = base ?? ThemeFonts(ui: "system", editor: "system-mono", preview: "system")
        guard let value else { return fonts }
        guard case .object(let object) = value else {
            issues.add("fonts", "expected an object, found \(value.kind)")
            return fonts
        }
        reportUnknownKeys(object, allowed: ["ui", "editor", "preview"], path: "fonts", issues: &issues)
        for (key, keyPath) in [("ui", \ThemeFonts.ui), ("editor", \.editor), ("preview", \.preview)] {
            guard let entry = object[key] else { continue }
            if case .string(let name) = entry, !name.isEmpty, name.count <= 100, !hasControlCharacters(name) {
                fonts[keyPath: keyPath] = name
            } else {
                issues.add("fonts." + key, "expected a font name of 1 to 100 characters")
            }
        }
        return fonts
    }
}
