import Foundation

/// How the page picks light or dark rendering (diagrams and the default colours).
public enum PreviewColorScheme: String, Sendable, Equatable {
    case system
    case light
    case dark
}

/// CSS variables of the app theme (`--n62-*`, docs/14), validated. They are handed to the page one by one and
/// set as properties of the root element, so a value can only be a value: never a rule, a second declaration or
/// a `url()`. What does not pass is dropped and listed in `rejected`.
public struct PreviewTheme: Sendable, Equatable {
    /// Accepted variables: `--n62-<name>` -> value.
    public private(set) var variables: [String: String]
    /// Declarations that were refused (the text as given).
    public private(set) var rejected: [String]

    public init() {
        variables = [:]
        rejected = []
    }

    /// Parses `--n62-bg: #fff; --n62-fg: #111;` (the output of ThemeKit for the preview).
    public init(css: String) {
        var accepted: [String: String] = [:]
        var refused: [String] = []
        for declaration in css.split(separator: ";", omittingEmptySubsequences: true) {
            let trimmed = declaration.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let colon = trimmed.firstIndex(of: ":") else {
                refused.append(trimmed)
                continue
            }
            let name = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if Self.isValid(name: name, value: value) { accepted[name] = value } else { refused.append(trimmed) }
        }
        variables = accepted
        rejected = refused
    }

    public init(variables: [String: String]) {
        var accepted: [String: String] = [:]
        var refused: [String] = []
        for (name, value) in variables.sorted(by: { $0.key < $1.key }) {
            if Self.isValid(name: name, value: value) {
                accepted[name] = value
            } else {
                refused.append("\(name): \(value)")
            }
        }
        self.variables = accepted
        rejected = refused
    }

    private static let name = regex("^--n62-[a-z0-9]+(?:-[a-z0-9]+){0,5}$")
    private static let forbidden = regex(
        #"url\s*\(|image-set|expression|javascript|attr\s*\(|env\s*\(|src\s*\("#, options: [.caseInsensitive])
    // letters, digits, spaces and the punctuation of colours, lengths, font lists and calc()
    private static let allowed: CharacterSet = {
        var set = CharacterSet.letters
        set.formUnion(.decimalDigits)
        set.insert(charactersIn: " #%.,()/'\"+*_-")
        return set
    }()

    private static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern, options: options)
        } catch {
            preconditionFailure("invalid built-in pattern \(pattern)")
        }
    }

    /// The same rules as `validTheme` in the page (Web/src/bridge.js), which checks again.
    public static func isValid(name: String, value: String) -> Bool {
        let nameRange = NSRange(name.startIndex..., in: name)
        guard self.name.firstMatch(in: name, range: nameRange) != nil else { return false }
        guard !value.isEmpty, value.utf16.count <= 200, value.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return false
        }
        return forbidden.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) == nil
    }
}
