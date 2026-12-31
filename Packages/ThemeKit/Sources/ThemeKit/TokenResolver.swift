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

    /// The parts painted with a gradient: the ones that share the gradient of the sidebar (none without
    /// `sidebar.bgEnd`, and a part the theme colors itself keeps its color), and the ones with an end color of their
    /// own (`rail.bgEnd`, `inspector.bgEnd`).
    var gradientAreas: Set<WindowArea> {
        var areas: Set<WindowArea> = []
        if expressions[.railBGEnd] != nil { areas.insert(.rail) }
        if expressions[.inspectorBGEnd] != nil { areas.insert(.inspector) }
        guard expressions[.sidebarBGEnd] != nil else { return areas }
        areas.insert(.sidebar)
        if expressions[.railBG] == nil { areas.insert(.rail) }
        if expressions[.toolbarBG] == nil { areas.insert(.toolbar) }
        return areas
    }

    /// The tokens of schema 2 the theme sets itself.
    var ownSchema2: Set<ColorToken> { Set(expressions.keys.filter(\.isSchema2)) }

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
        // The end of that rail is the end of the sidebar.
        let sharedEnd = token == .railBGEnd && expressions[.railBG] == nil && expressions[.sidebarBGEnd] != nil
        let shared: TokenExpression? =
            gradientRail ? .reference(.sidebarBG) : sharedEnd ? .reference(.sidebarBGEnd) : nil
        if found == nil, let fallback = shared ?? token.fallback(for: appearance) {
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
        case .label(let token):
            guard let fill = resolve(token), let page = resolve(.background) else { return nil }
            let drawn = fill.composited(over: page.withAlpha(1))
            return Contrast.ratio(.white, drawn) >= Contrast.aaNormalText ? .white : .black
        case .menuWindowBox:
            return menuWindowBox()
        }
    }

    /// The window (`menuWindow.bg`, else the sidebar with the middle of its gradient) brought three quarters of the way
    /// to the page, so that the colors the editor made for the page read in the box. A window that is the page is told
    /// apart by a little of the text.
    private mutating func menuWindowBox() -> RGBA? {
        guard let page = resolve(.background)?.withAlpha(1), let text = resolve(.text)?.withAlpha(1),
            let top = resolve(.menuWindowBG)?.composited(over: page),
            let bottom = resolve(.sidebarBGEnd)?.composited(over: page)
        else { return nil }
        var grounds = [top]
        if expressions[.sidebarBGEnd] != nil, expressions[.menuWindowBG] == nil {
            grounds += [ResolvedTokens.middle(top, bottom), bottom]
        }
        let middle = grounds.dropFirst().reduce(grounds[0]) { $0.mixed(with: $1, amount: 0.5) }
        var color = middle.mixed(with: page, amount: 0.75)
        for step in 1...10 where grounds.contains(where: { Contrast.ratio(color, $0) < Self.menuWindowBoxMinimum }) {
            color = page.mixed(with: text, amount: Double(step) * 0.015)
        }
        return color
    }

    /// How much the box of the menu bar window differs from the window at least.
    private static let menuWindowBoxMinimum = 1.03
}
