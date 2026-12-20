import Foundation

/// The CSS custom properties (`--n62-*`) of a theme for the preview and the HTML/PDF export.
///
/// The output is deterministic: the variables come in a fixed order (the order of `ColorToken`, then the font and
/// option variables in the order of the theme), numbers are formatted without any locale, names and strings are
/// escaped.
public enum ThemeCSS {
    /// A block of custom properties for one appearance of a theme.
    ///
    /// - Parameters:
    ///   - accent: the user's accent color, if it overrides the theme's.
    ///   - options: stored option values (see `Theme.effectiveOptions(stored:)`); option variables are named
    ///     `--n62-opt-<id in kebab case>` (toggle `1`/`0`, slider a number, color a color, select a string).
    ///     Options of type `folders` have no CSS variable.
    ///   - selector: the selector of the block. It is inserted as is, so it must be a plain selector; if it
    ///     contains `{`, `}`, `;`, `<`, `>`, a comment or a line break, `:root` is used instead.
    /// - Returns: `nil` when the theme does not define `appearance`.
    public static func render(
        _ theme: Theme, appearance: Appearance, accent: RGBA? = nil, options stored: [String: OptionValue] = [:],
        selector: String = ":root"
    ) -> String? {
        guard let base = theme.resolved(appearance) else { return nil }
        let readable = accent.map { readableAccent($0, on: base[.background]) }
        guard let tokens = theme.resolved(appearance, accent: readable) else { return nil }
        var lines = ["\(safeSelector(selector)) {", "  color-scheme: \(appearance.rawValue);"]
        for (token, color) in tokens.all {
            lines.append("  \(token.cssName): \(color.css);")
        }
        lines.append("  --n62-highlight-weight: \(tokens.highlightBold ? 700 : 400);")
        lines.append("  --n62-font-ui: \(fontStack(theme.fonts.ui, role: .ui));")
        lines.append("  --n62-font-editor: \(fontStack(theme.fonts.editor, role: .editor));")
        lines.append("  --n62-font-preview: \(fontStack(theme.fonts.preview, role: .preview));")
        let values = theme.effectiveOptions(stored: stored)
        for option in theme.options {
            guard let value = values[option.id], let css = optionCSS(value, option: option) else { continue }
            lines.append("  --n62-opt-\(ColorToken.kebab(option.id)): \(css);")
        }
        for variable in theme.fixedVariables { lines.append("  \(variable)") }
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    /// The accent the page is drawn with. The accent of the user is global (one for every theme and both
    /// appearances), so one picked for another page can be nearly invisible on this one, and headings and links of
    /// the built-in themes are the accent. A color below 3 : 1 on the page background (a pale one on white, a dark
    /// one on black) is moved toward black or white until it reaches AA (4.5 : 1); any other is kept as chosen.
    static func readableAccent(_ accent: RGBA, on background: RGBA) -> RGBA {
        let color = accent.withAlpha(1)
        guard Contrast.ratio(color, background) < Contrast.aaLargeText else { return accent }
        let target = Contrast.ratio(.black, background) >= Contrast.ratio(.white, background) ? RGBA.black : .white
        for step in 1...20 {
            let shade = color.mixed(with: target, amount: Double(step) / 20)
            if Contrast.ratio(shade, background) >= Contrast.aaNormalText { return shade }
        }
        return target
    }

    private static func safeSelector(_ selector: String) -> String {
        let forbidden = ["{", "}", ";", "<", ">", "/*", "*/", "\n", "\r", "\\"]
        let trimmed = selector.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty || forbidden.contains(where: { trimmed.contains($0) }) { return ":root" }
        return trimmed
    }

    private static func optionCSS(_ value: OptionValue, option: ThemeOption) -> String? {
        switch (option.kind, value) {
        case (.toggle, .bool(let flag)): flag ? "1" : "0"
        case (.slider, .number(let number)): number.isFinite ? formatNumber(number) : nil
        case (.color, .string(let text)): RGBA(hex: text)?.css
        case (.select, .string(let text)): quotedString(text)
        default: nil
        }
    }

    enum FontRole {
        case ui
        case editor
        case preview
    }

    static func fontStack(_ name: String, role: FontRole) -> String {
        switch name {
        case "system": return "system-ui, -apple-system, sans-serif"
        case "system-mono": return "ui-monospace, SFMono-Regular, Menlo, monospace"
        case "system-serif": return "ui-serif, \"New York\", Georgia, serif"
        default:
            let fallback = role == .editor ? "monospace" : "sans-serif"
            return "\(quotedString(name)), \(fallback)"
        }
    }

    /// A CSS string literal: `"` and `\` escaped, control characters and `<`, `>` written as `\HEX `.
    static func quotedString(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"", "\\":
                result += "\\" + String(scalar)
            case "<", ">", "&":
                result += "\\" + String(scalar.value, radix: 16) + " "
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    result += "\\" + String(scalar.value, radix: 16) + " "
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result + "\""
    }

    /// A number with at most 4 decimals, without trailing zeros and independent of the locale (`0.15`, `700`).
    static func formatNumber(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let limit = 1e12
        let scaled = (min(max(value, -limit), limit) * 10000).rounded()
        if scaled == 0 { return "0" }
        let integer = Int64(scaled)
        let magnitude = integer < 0 ? -integer : integer
        let whole = magnitude / 10000
        var fraction = String(magnitude % 10000)
        fraction = String(repeating: "0", count: 4 - fraction.count) + fraction
        while fraction.hasSuffix("0") { fraction.removeLast() }
        return (integer < 0 ? "-" : "") + String(whole) + (fraction.isEmpty ? "" : "." + fraction)
    }
}

extension RGBA {
    /// The color as CSS: `#RRGGBB`, or `rgba(r, g, b, a)` when it is translucent (alpha with up to 3 decimals).
    public var css: String {
        let bytes = components8
        if bytes.alpha == 255 { return hex }
        let alphaText = ThemeCSS.formatNumber((min(max(alpha, 0), 1) * 1000).rounded() / 1000)
        return "rgba(\(bytes.red), \(bytes.green), \(bytes.blue), \(alphaText))"
    }
}
