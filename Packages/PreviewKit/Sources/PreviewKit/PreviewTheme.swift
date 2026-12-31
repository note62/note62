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

    /// The custom CSS of the user theme (`preview.css`, docs/14), applied after the built-in stylesheet. Unlike the
    /// variables it is whole rules. It cannot widen what the page may load: the Content-Security-Policy comes
    /// from the scheme handler, not from the page. Empty when there is none or it was refused.
    /// What the page gets: the rules of the surfaces the theme colors, the CSS of the theme and then the enabled snippets of the vault (#995), so a snippet
    /// overrides the theme. One text for one `<style>` element, so there is a single injection point.
    public var customCSS: String {
        [surfaceCSS, themeCSS, snippetCSS].filter { !$0.isEmpty }.joined(separator: "\n")
    }
    private var surfaceCSS: String = ""
    private var themeCSS: String = ""
    private var snippetCSS: String = ""

    /// The most custom CSS the page takes (the limit of `ThemeLoader.maxPreviewCSSSize`).
    public static let maxCustomCSSBytes = 512 * 1024

    /// The most the enabled snippets of a vault add together (each one has a smaller limit of its own, docs/14).
    public static let maxSnippetCSSBytes = 256 * 1024

    /// Sets the rules for the surfaces the theme colors itself (`ThemeCSS.surfaceRules`). Apart from the custom CSS, so
    /// that a custom CSS that is refused does not take them along.
    @discardableResult
    public mutating func setSurfaceCSS(_ css: String?) -> Bool {
        let accepted = Self.accepted(css, limit: Self.maxCustomCSSBytes)
        surfaceCSS = accepted ?? ""
        return accepted != nil
    }

    /// Sets the custom CSS. Text that is too large or contains `</style` is refused (it never goes into a page).
    /// - Returns: whether it was accepted; `nil` or empty text is accepted and clears it.
    @discardableResult
    public mutating func setCustomCSS(_ css: String?) -> Bool {
        guard let css = Self.accepted(css, limit: Self.maxCustomCSSBytes) else {
            themeCSS = ""
            return false
        }
        themeCSS = css
        return true
    }

    /// Sets the CSS of the enabled snippets of the vault (already joined, in file name order). The same rules as
    /// for the CSS of the theme, with the limit of the snippets; refused text leaves the page without snippets.
    @discardableResult
    public mutating func setSnippetCSS(_ css: String?) -> Bool {
        guard let css = Self.accepted(css, limit: Self.maxSnippetCSSBytes) else {
            snippetCSS = ""
            return false
        }
        snippetCSS = css
        return true
    }

    /// `css` when it may go into a page (`""` for none), `nil` when it is too large or contains `</style`.
    private static func accepted(_ css: String?, limit: Int) -> String? {
        guard let css, !css.isEmpty else { return "" }
        guard css.utf8.count <= limit, css.range(of: "</style", options: .caseInsensitive) == nil else { return nil }
        return css
    }

    /// Light or dark, when the CSS says so (`color-scheme: dark;`, which ThemeKit writes).
    public private(set) var colorScheme: PreviewColorScheme?

    /// Parses `--n62-background: #fff; --n62-text: #111;` or a whole `:root { … }` block, which is what ThemeKit
    /// writes for the preview (the selector is ignored: the variables always go to the root element).
    public init(css: String) {
        var accepted: [String: String] = [:]
        var refused: [String] = []
        var scheme: PreviewColorScheme?
        var body = Substring(css)
        if let open = css.firstIndex(of: "{") {
            guard let close = css.lastIndex(of: "}"), open < close else {
                variables = [:]
                rejected = [css]
                return
            }
            body = css[css.index(after: open)..<close]
        }
        for declaration in body.split(separator: ";", omittingEmptySubsequences: true) {
            let trimmed = declaration.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let colon = trimmed.firstIndex(of: ":") else {
                refused.append(trimmed)
                continue
            }
            let name = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
            let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "color-scheme", let known = PreviewColorScheme(rawValue: value), known != .system {
                scheme = known
            } else if Self.isValid(name: name, value: value) {
                accepted[name] = value
            } else {
                refused.append(trimmed)
            }
        }
        variables = accepted
        rejected = refused
        colorScheme = scheme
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

    private static let name = regex("^--n62-[a-z0-9]+(?:-[a-z0-9]+){0,8}$")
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
