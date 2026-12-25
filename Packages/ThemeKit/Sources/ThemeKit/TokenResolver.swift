import Foundation

/// Resolves the expressions of one appearance to colors: follows references, detects cycles, mixes in OKLCH.
struct TokenResolver {
    private let expressions: [ColorToken: TokenExpression]
    private let pathPrefix: String
    private let appearance: Appearance
    private let fallbackChrome: RGBA?
    private var resolved: [ColorToken: RGBA] = [:]
    private var failed: Set<ColorToken> = []
    private var stack: [ColorToken] = []
    private(set) var issues = IssueCollector()

    /// - Parameters:
    ///   - expressions: the complete token set of the appearance.
    ///   - pathPrefix: the JSON path of the appearance (`tokens.light`), for error messages.
    ///   - appearance: the appearance, for the fallbacks of the window tokens (`ColorToken.fallback(for:)`).
    ///   - fallbackChrome: replaces `chrome` in the fallbacks only (the tinted chrome of the options `tintedChrome`
    ///     and `chromeAmount`), so that the bars the theme does not color itself follow the tint.
    init(
        expressions: [ColorToken: TokenExpression], pathPrefix: String, appearance: Appearance,
        fallbackChrome: RGBA? = nil
    ) {
        self.expressions = expressions
        self.pathPrefix = pathPrefix
        self.appearance = appearance
        self.fallbackChrome = fallbackChrome
    }

    /// The parts that share the gradient of the sidebar: none without `sidebar.bgEnd`, and a part the theme
    /// colors itself keeps its color.
    var gradientAreas: Set<WindowArea> {
        guard expressions[.sidebarBGEnd] != nil else { return [] }
        var areas: Set<WindowArea> = [.sidebar]
        if expressions[.railBG] == nil { areas.insert(.rail) }
        if expressions[.toolbarBG] == nil { areas.insert(.toolbar) }
        return areas
    }

    /// Resolves every token in the order of `ColorToken.allCases`. Returns `nil` when any token fails; the
    /// reasons are in `issues`.
    mutating func resolveAll() -> [ColorToken: RGBA]? {
        for token in ColorToken.allCases { _ = resolve(token) }
        return issues.isEmpty && failed.isEmpty ? resolved : nil
    }

    private mutating func resolve(_ token: ColorToken) -> RGBA? {
        if let color = resolved[token] { return color }
        if failed.contains(token) { return nil }
        if let start = stack.firstIndex(of: token) {
            let cycle = Array(stack[start...]) + [token]
            let chain = cycle.map(\.rawValue).joined(separator: " → ")
            issues.add(joinPath(pathPrefix, cycle[0].rawValue), "cyclic reference: \(chain)")
            failed.formUnion(stack[start...])
            return nil
        }
        var isFallback = false
        var found = expressions[token]
        // With a gradient the rail is part of it, unless the theme colors the rail itself.
        let gradientRail = token == .railBG && expressions[.sidebarBGEnd] != nil
        if found == nil, let fallback = gradientRail ? .reference(.sidebarBG) : token.fallback(for: appearance) {
            found = fallback
            isFallback = true
        }
        guard let expression = found else {
            issues.add(joinPath(pathPrefix, token.rawValue), "missing token")
            failed.insert(token)
            return nil
        }
        stack.append(token)
        let color = evaluate(expression, inFallback: isFallback)
        stack.removeLast()
        guard let color else {
            failed.insert(token)
            return nil
        }
        resolved[token] = color
        return color
    }

    private mutating func evaluate(_ expression: TokenExpression, inFallback: Bool = false) -> RGBA? {
        switch expression {
        case .color(let color):
            return color
        case .reference(let token):
            if inFallback, token == .chrome, let fallbackChrome { return fallbackChrome }
            return resolve(token)
        case .mix(let first, let second, let amount):
            guard let a = evaluate(first, inFallback: inFallback), let b = evaluate(second, inFallback: inFallback)
            else { return nil }
            return a.mixed(with: b, amount: amount)
        case .alpha(let inner, let alpha):
            return evaluate(inner, inFallback: inFallback)?.withAlpha(alpha)
        }
    }
}
