import Foundation

/// Resolves the expressions of one appearance to colors: follows references, detects cycles, mixes in OKLCH.
struct TokenResolver {
    private let expressions: [ColorToken: TokenExpression]
    private let pathPrefix: String
    private var resolved: [ColorToken: RGBA] = [:]
    private var failed: Set<ColorToken> = []
    private var stack: [ColorToken] = []
    private(set) var issues = IssueCollector()

    /// - Parameters:
    ///   - expressions: the complete token set of the appearance.
    ///   - pathPrefix: the JSON path of the appearance (`tokens.light`), for error messages.
    init(expressions: [ColorToken: TokenExpression], pathPrefix: String) {
        self.expressions = expressions
        self.pathPrefix = pathPrefix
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
        guard let expression = expressions[token] else {
            issues.add(joinPath(pathPrefix, token.rawValue), "missing token")
            failed.insert(token)
            return nil
        }
        stack.append(token)
        let color = evaluate(expression)
        stack.removeLast()
        guard let color else {
            failed.insert(token)
            return nil
        }
        resolved[token] = color
        return color
    }

    private mutating func evaluate(_ expression: TokenExpression) -> RGBA? {
        switch expression {
        case .color(let color):
            return color
        case .reference(let token):
            return resolve(token)
        case .mix(let first, let second, let amount):
            guard let a = evaluate(first), let b = evaluate(second) else { return nil }
            return a.mixed(with: b, amount: amount)
        case .alpha(let inner, let alpha):
            return evaluate(inner)?.withAlpha(alpha)
        }
    }
}
