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

    public var description: String { path.isEmpty ? message : "\(path): \(message)" }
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
}

/// Collects issues while validating; stops collecting after `ThemeValidationError.maxIssues`.
struct IssueCollector {
    private(set) var issues: [ThemeIssue] = []

    var isEmpty: Bool { issues.isEmpty }

    mutating func add(_ path: String, _ message: String) {
        guard issues.count < ThemeValidationError.maxIssues else { return }
        issues.append(ThemeIssue(path: path, message: message))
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
