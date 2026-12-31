/// The bright colors of the marks of a state: the tint of a badge or a banner ("success", "warning"). They are fills, not
/// text, so they are brighter than `state.success` and `state.warning`. A theme that sets the token gets its own color
/// in the marks too; without it they are the fixed colors the app always had.
public enum StateMark: Sendable, CaseIterable {
    case success, warning

    /// The token of the state.
    public var token: ColorToken { self == .success ? .stateSuccess : .stateWarning }

    public func color(in tokens: ResolvedTokens) -> RGBA {
        if tokens.sets(token) { return tokens[token] }
        return switch (self, tokens.appearance) {
        case (.success, .light): RGBA(red: 0x22 / 255, green: 0xA3 / 255, blue: 0x55 / 255)
        case (.success, .dark): RGBA(red: 0x3D / 255, green: 0xC8 / 255, blue: 0x78 / 255)
        case (.warning, .light): RGBA(red: 0xE8 / 255, green: 0x92 / 255, blue: 0x0E / 255)
        case (.warning, .dark): RGBA(red: 0xF0 / 255, green: 0xA1 / 255, blue: 0x3A / 255)
        }
    }
}
