import Foundation

/// Reads and validates `theme.json`.
enum ThemeParser {
    typealias TokenSets = [Appearance: TokenSet]
    /// The maximum size of a `theme.json`.
    static let maxSize = 256 * 1024
    private static let topLevelKeys: Set<String> = [
        "schemaVersion", "id", "name", "version", "author", "appearances", "tokens", "fonts", "options",
    ]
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
        let header = parseHeader(object, issues: &issues)
        let appearances = parseAppearances(object["appearances"], issues: &issues)
        let own = parseTokens(object["tokens"], declared: appearances, issues: &issues)
        let fonts = parseFonts(object["fonts"], base: base?.fonts, issues: &issues)
        var options: [ThemeOption] = []
        if let value = object["options"] { options = ThemeOptionParser.parse(value, path: "options", issues: &issues) }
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
                resolved[appearance] = ResolvedTokens(
                    appearance: appearance, colors: colors, highlightBold: set.highlightBold ?? false,
                    gradientAreas: resolver.gradientAreas)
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
            fonts: fonts, options: options, tokens: merged, resolved: resolved)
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
        if let schema = object["schemaVersion"], schema != .number(Double(Theme.supportedSchemaVersion)) {
            issues.add(
                "schemaVersion", "unsupported schema version (this version reads \(Theme.supportedSchemaVersion))")
        }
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

    private static func parseTokens(_ value: JSONValue?, declared: [Appearance], issues: inout Issues) -> TokenSets {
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
            sets[appearance] = TokenParser.parseSet(inner, path: "tokens." + key, issues: &issues)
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
