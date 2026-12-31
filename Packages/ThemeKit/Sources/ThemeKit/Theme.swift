import Foundation

/// A validated theme (`theme.json`, see `docs/14-temata.md`). A `Theme` value is always loadable: every token of
/// every declared appearance resolves without a cycle or a missing reference, so `resolved(_:accent:)` cannot fail.
public struct Theme: Sendable, Equatable {
    /// The newest version of the `theme.json` schema an imported theme may have.
    public static let supportedSchemaVersion = 1
    /// The newest version the themes of the app may have. Version 2 adds `style` and new
    /// tokens (`ColorToken.isSchema2`); it opens to imported themes when
    /// the whole app draws it (#1654).
    static let builtInSchemaVersion = 2

    /// A stable identifier, also the name of the theme folder (`a-z`, `0-9`, `-`).
    public let id: String
    public let name: String
    /// The version of the theme (`1.0.0`), not of the schema.
    public let version: String
    public let author: String?
    /// The version of the schema the theme is written in. In version 1 `inspector.*` colors the Mac only.
    public let schemaVersion: Int
    /// The appearances the theme defines, in the order light, dark.
    public let appearances: [Appearance]
    public let fonts: ThemeFonts
    public let options: [ThemeOption]
    /// The measures and shapes, the same in both appearances.
    public let style: ThemeStyle

    /// Tokens of each declared appearance after merging with the default theme: always complete.
    let tokens: [Appearance: TokenSet]
    private let resolvedBase: [Appearance: ResolvedTokens]
    /// The localization key of the name of a built-in theme; `nil` for user themes.
    let nameKey: String?
    /// CSS declarations (`--n62-opt-…: value;`) a built-in theme fixes itself instead of offering an option
    /// (the tint of the chrome); empty for user themes.
    let fixedVariables: [String]

    var resolvedTokens: [Appearance: ResolvedTokens] { resolvedBase }

    /// The name to show: translated for the built-in themes, the `name` of `theme.json` for user themes.
    public func localizedName(languages: [String] = Locale.preferredLanguages) -> String {
        guard let nameKey else { return name }
        return ThemeText.localized(key: nameKey).resolved(languages: languages)
    }

    init(
        id: String, name: String, version: String, author: String?, appearances: [Appearance], fonts: ThemeFonts,
        options: [ThemeOption], tokens: [Appearance: TokenSet], resolved: [Appearance: ResolvedTokens],
        style: ThemeStyle = .standard, nameKey: String? = nil, fixedVariables: [String] = [], schemaVersion: Int = 1
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.version = version
        self.author = author
        self.appearances = appearances
        self.fonts = fonts
        self.options = options
        self.style = style
        self.tokens = tokens
        self.resolvedBase = resolved
        self.nameKey = nameKey
        self.fixedVariables = fixedVariables
    }

    /// Reads and validates a `theme.json`. Tokens the theme does not define come from the default theme `note62`.
    /// - Throws: `ThemeValidationError` with the path of every problem.
    public init(json: Data) throws(ThemeValidationError) {
        self = try ThemeParser.parse(json, base: Theme.note62)
    }

    /// Whether the theme defines this appearance.
    public func supports(_ appearance: Appearance) -> Bool { appearances.contains(appearance) }

    /// The colors of an appearance, or `nil` when the theme does not define it.
    /// - Parameter accent: replaces the `accent` token (the user's accent color); tokens derived from `accent`
    ///   follow it.
    /// - Parameter fallbackChrome: replaces `chrome` in the fallbacks of the window tokens (the tinted chrome): the
    ///   bars whose own token the theme does not set take this color.
    public func resolved(
        _ appearance: Appearance, accent: RGBA? = nil, fallbackChrome: RGBA? = nil
    ) -> ResolvedTokens? {
        guard let base = resolvedBase[appearance], var set = tokens[appearance] else { return nil }
        guard accent != nil || fallbackChrome != nil else { return base }
        if let accent { set.colors[.accent] = .color(accent.withAlpha(1)) }
        var resolver = TokenResolver(
            expressions: set.colors, pathPrefix: "", appearance: appearance, fallbackChrome: fallbackChrome)
        guard let colors = resolver.resolveAll() else { return base }
        return ResolvedTokens(
            appearance: appearance, colors: colors, highlightBold: base.highlightBold,
            gradientAreas: resolver.gradientAreas, own: resolver.ownSchema2, style: style)
    }

    /// The accent to draw text with (headings, links, wikilinks) on the page of `appearance`: the one place that
    /// decides it, for the preview and export (`ThemeCSS`) and for the editor.
    ///
    /// The accent of the user is global (one for every theme and both appearances), so one picked for another page
    /// can be nearly invisible on this one, and headings and links of the built-in themes are the accent. A color
    /// below 3 : 1 on the page background (a pale one on white, a dark one on black) is moved toward black or white
    /// until it reaches AA (4.5 : 1); any other is kept as chosen. `nil` stays `nil`, and so does the accent of a
    /// theme that does not define `appearance`.
    public func readableAccent(_ accent: RGBA?, in appearance: Appearance) -> RGBA? {
        guard let accent, let background = resolvedBase[appearance]?[.background] else { return accent }
        let color = accent.withAlpha(1)
        guard Contrast.ratio(color, background) < Contrast.aaLargeText else { return accent }
        let target = Contrast.ratio(.black, background) >= Contrast.ratio(.white, background) ? RGBA.black : .white
        for step in 1...20 {
            let shade = color.mixed(with: target, amount: Double(step) / 20)
            if Contrast.ratio(shade, background) >= Contrast.aaNormalText { return shade }
        }
        return target
    }

    /// Whether the theme sets a window token itself (and does not leave it to the fallback).
    public func defines(_ token: ColorToken, in appearance: Appearance) -> Bool {
        tokens[appearance]?.colors[token] != nil
    }

    /// The values of all options: the default of each, replaced by the valid stored value. Stored values of
    /// options the theme does not have (or of another type) are ignored.
    public func effectiveOptions(stored: [String: OptionValue] = [:]) -> [String: OptionValue] {
        var values: [String: OptionValue] = [:]
        for option in options {
            values[option.id] = stored[option.id].flatMap { option.validated($0) } ?? option.defaultValue
        }
        return values
    }
}
