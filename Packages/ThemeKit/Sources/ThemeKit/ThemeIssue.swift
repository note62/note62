import Foundation

/// One problem found while validating a theme: where (`path` in `theme.json`, e.g. `tokens.dark.tag.bg`, empty
/// for the whole file) and what.
public struct ThemeIssue: Sendable, Hashable, CustomStringConvertible {
    public var path: String
    public var message: String

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }

    /// The key and the arguments of a message with translations. The others are for the author of the theme only and
    /// stay English.
    private var key: String?
    private var arguments: [String] = []

    private init(path: String, key: String, arguments: [String] = []) {
        self.init(path: path, message: ThemeText.formatted(key, arguments, languages: ["en"]))
        self.key = key
        self.arguments = arguments
    }

    public var description: String { path.isEmpty ? message : "\(path): \(message)" }

    /// ``description`` in the first of `languages` the package is translated into; a message without translations is
    /// English.
    public func localizedDescription(languages: [String] = Locale.preferredLanguages) -> String {
        guard let key else { return description }
        let text = ThemeText.formatted(key, arguments, languages: languages)
        return path.isEmpty ? text : "\(path): \(text)"
    }

    /// The one problem that is no mistake of the author: the person needs a newer app.
    static let needsNewerApp = ThemeIssue(path: "", key: "theme.issue.newerApp")

    static func needsSchema2(_ name: String, path: String) -> ThemeIssue {
        ThemeIssue(path: path, key: "theme.issue.needsSchema", arguments: [quoted(name)])
    }

    static func unreadable(
        _ token: ColorToken, _ color: RGBA, on ground: (token: ColorToken, color: RGBA),
        ratio: (found: Double, minimum: Double),
        in appearance: Appearance
    ) -> ThemeIssue {
        // Rounded down: 2.99 is not 3.
        let shown = ThemeCSS.formatNumber((ratio.found * 10).rounded(.down) / 10)
        return ThemeIssue(
            path: "tokens.\(appearance.rawValue).\(token.rawValue)", key: "theme.issue.unreadable",
            arguments: [
                token.rawValue + " " + color.hex, ground.token.rawValue + " " + ground.color.hex, shown,
                ThemeCSS.formatNumber(ratio.minimum),
            ])
    }

    static func previewCSS(_ problem: PreviewCSSProblem) -> ThemeIssue {
        ThemeIssue(path: "", key: problem.key, arguments: problem.arguments)
    }
}

/// A theme that cannot be loaded. Lists every problem found (at most `ThemeValidationError.maxIssues`), in a
/// stable order.
public struct ThemeValidationError: Error, Sendable, Equatable, CustomStringConvertible {
    public static let maxIssues = 50

    public var issues: [ThemeIssue]

    public init(issues: [ThemeIssue]) {
        self.issues = issues
    }

    public init(path: String = "", message: String) {
        self.issues = [ThemeIssue(path: path, message: message)]
    }

    public var description: String { issues.map(\.description).joined(separator: "\n") }

    /// Whether only a newer app is missing: the theme may be all right.
    var needsNewerApp: Bool { issues == [.needsNewerApp] }

    /// What to show to the person: that a newer app is needed, or a sentence that the lines below it are for the author
    /// of the theme, and the problems.
    public func localizedLines(languages: [String] = Locale.preferredLanguages) -> [String] {
        let lines = issues.map { $0.localizedDescription(languages: languages) }
        return needsNewerApp ? lines : [ThemeText.lookup("theme.issues.forAuthor", languages: languages)] + lines
    }
}

/// Collects issues while validating; stops collecting after `ThemeValidationError.maxIssues`.
struct IssueCollector {
    private(set) var issues: [ThemeIssue] = []

    var isEmpty: Bool { issues.isEmpty }

    mutating func add(_ path: String, _ message: String) { add(ThemeIssue(path: path, message: message)) }

    mutating func add(_ issue: ThemeIssue) {
        guard issues.count < ThemeValidationError.maxIssues else { return }
        issues.append(issue)
    }

    func throwIfNeeded() throws(ThemeValidationError) {
        if !issues.isEmpty { throw ThemeValidationError(issues: issues) }
    }
}

/// Joins JSON path components: `join("tokens", "dark")` is `tokens.dark`, an empty prefix is dropped.
func joinPath(_ prefix: String, _ key: String) -> String {
    prefix.isEmpty ? key : prefix + "." + key
}

/// A user string shortened and quoted for an error message.
func quoted(_ text: String) -> String {
    let limit = 40
    let cleaned = String(text.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7F ? "?" : Character($0) })
    return cleaned.count > limit ? "\"\(cleaned.prefix(limit))…\"" : "\"\(cleaned)\""
}

typealias Issues = IssueCollector
