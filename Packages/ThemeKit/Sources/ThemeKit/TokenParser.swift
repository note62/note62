import Foundation

/// Parses the `tokens.<appearance>` objects of `theme.json` into token expressions.
enum TokenParser {
    typealias Expr = TokenExpression
    /// The maximum nesting of `mix` / `alpha`.
    static let maxDepth = 8

    /// Parses the tokens of one appearance. Reports unknown keys, wrong types, invalid colors, unknown references.
    static func parseSet(_ value: JSONValue, path: String, issues: inout Issues) -> TokenSet {
        var set = TokenSet()
        guard case .object(let object) = value else {
            issues.add(path, "expected an object, found \(value.kind)")
            return set
        }
        walk(object, group: "", path: path, set: &set, issues: &issues)
        return set
    }

    private static func walk(
        _ object: JSONObject, group: String, path: String, set: inout TokenSet, issues: inout Issues
    ) {
        for key in object.keys.sorted() {
            guard let value = object[key] else { continue }
            let full = joinPath(group, key)
            let keyPath = joinPath(path, key)
            if key.contains(".") {
                issues.add(keyPath, "unknown token (nest the object instead of using a dotted key)")
            } else if let token = ColorToken(rawValue: full) {
                if let expression = parseExpression(value, path: keyPath, depth: 0, issues: &issues) {
                    set.colors[token] = expression
                }
            } else if ColorToken.retiredPaths.contains(full) {
                continue
            } else if full == ColorToken.highlightBoldPath {
                if case .bool(let bold) = value {
                    set.highlightBold = bold
                } else {
                    issues.add(keyPath, "expected a boolean, found \(value.kind)")
                }
            } else if ColorToken.groups.contains(full) {
                if case .object(let inner) = value {
                    walk(inner, group: full, path: keyPath, set: &set, issues: &issues)
                } else {
                    issues.add(keyPath, "expected an object with the keys of the group, found \(value.kind)")
                }
            } else {
                issues.add(keyPath, "unknown token")
            }
        }
    }

    /// Parses a color expression: `"#RRGGBB"`, `"token"`, `{ "mix": [a, b, amount] }`, `{ "alpha": [a, alpha] }`.
    static func parseExpression(_ value: JSONValue, path: String, depth: Int, issues: inout Issues) -> Expr? {
        switch value {
        case .string(let text):
            return parseString(text, path: path, issues: &issues)
        case .object(let object):
            guard depth < maxDepth else {
                issues.add(path, "expressions are nested too deeply (at most \(maxDepth) levels)")
                return nil
            }
            guard object.count == 1, let key = object.keys.first, let operands = object[key] else {
                issues.add(path, "expected an object with exactly one key, mix or alpha")
                return nil
            }
            switch key {
            case "mix": return parseMix(operands, path: path + ".mix", depth: depth, issues: &issues)
            case "alpha": return parseAlpha(operands, path: path + ".alpha", depth: depth, issues: &issues)
            default:
                issues.add(joinPath(path, key), "unknown key (mix or alpha)")
                return nil
            }
        default:
            issues.add(path, "expected a color (\"#RRGGBB\", a token name, mix or alpha), found \(value.kind)")
            return nil
        }
    }

    private static func parseString(_ text: String, path: String, issues: inout Issues) -> Expr? {
        if text.hasPrefix("#") {
            if let color = RGBA(hex: text) { return .color(color) }
            issues.add(path, "invalid color \(quoted(text)) (expected #RGB, #RRGGBB or #RRGGBBAA)")
            return nil
        }
        if let token = ColorToken(rawValue: text) { return .reference(token) }
        if ColorToken.groups.contains(text) {
            issues.add(path, "reference \(quoted(text)) is a group of tokens, not a color (e.g. \"\(text).…\")")
        } else {
            issues.add(path, "unknown reference \(quoted(text)) (expected #RRGGBB or the name of a token)")
        }
        return nil
    }

    private static func parseMix(_ value: JSONValue, path: String, depth: Int, issues: inout Issues) -> Expr? {
        guard case .array(let items) = value, items.count == 3 else {
            issues.add(path, "expected an array [color, color, amount]")
            return nil
        }
        let first = parseExpression(items[0], path: path + "[0]", depth: depth + 1, issues: &issues)
        let second = parseExpression(items[1], path: path + "[1]", depth: depth + 1, issues: &issues)
        let amount = parseUnitNumber(items[2], path: path + "[2]", issues: &issues)
        guard let first, let second, let amount else { return nil }
        return .mix(first, second, amount: amount)
    }

    private static func parseAlpha(_ value: JSONValue, path: String, depth: Int, issues: inout Issues) -> Expr? {
        guard case .array(let items) = value, items.count == 2 else {
            issues.add(path, "expected an array [color, alpha]")
            return nil
        }
        let inner = parseExpression(items[0], path: path + "[0]", depth: depth + 1, issues: &issues)
        let alpha = parseUnitNumber(items[1], path: path + "[1]", issues: &issues)
        guard let inner, let alpha else { return nil }
        return .alpha(inner, alpha: alpha)
    }

    private static func parseUnitNumber(_ value: JSONValue, path: String, issues: inout Issues) -> Double? {
        guard case .number(let number) = value, number.isFinite else {
            issues.add(path, "expected a number from 0 to 1, found \(value.kind)")
            return nil
        }
        guard (0...1).contains(number) else {
            issues.add(path, "\(number) is out of range (0 to 1)")
            return nil
        }
        return number
    }
}
