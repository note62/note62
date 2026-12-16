/// What a callout may name in its attributes `[!name]{.red.home}` (docs/02): the palette, the icons and the
/// built-in types with their defaults. The preview (`Web/src/plugins/callouts.js`) has the same tables; a test
/// compares them, and `scripts/import-lucide.py` keeps the SVGs of `icons` (`Web/src/plugins/callout-icons.js`) in
/// step with this list and the pinned Lucide version.
public enum CalloutVocabulary {
    /// The colors of the palette of badges.
    public static let colors: [String] = ["gray", "blue", "green", "yellow", "orange", "red", "purple"]

    /// The built-in types (aliases are in `Callout.aliases`) with the default color and icon of each.
    public static let defaults: [String: (color: String, icon: String)] = [
        "note": ("blue", "pencil"), "info": ("blue", "info"), "tip": ("green", "lightbulb"),
        "success": ("green", "circle-check"), "question": ("yellow", "circle-help"),
        "warning": ("orange", "triangle-alert"), "danger": ("red", "zap"), "bug": ("red", "bug"),
        "example": ("purple", "list"), "quote": ("gray", "quote"), "you": ("blue", "user"),
        "agent": ("purple", "bot"),
    ]

    /// The names of the Lucide icons a callout may use: a fixed set, every one is also in the preview bundle.
    /// One name per line between the markers: the import script reads them from here.
    public static let icons: [String] = [
        // BEGIN ICONS
        "home", "user", "users", "bot", "star", "heart", "flag", "bookmark", "calendar", "clock", "lightbulb",
        "flame", "zap", "check", "x", "triangle-alert", "circle-alert", "info", "circle-help", "book", "code", "link",
        "map-pin", "mail", "phone", "camera", "music", "banknote", "shopping-cart", "gift", "lock", "key", "bug",
        "rocket", "target", "trophy", "coffee", "pencil", "list", "quote", "circle-check", "circle-x", "octagon-x",
        "shield", "thumbs-up", "thumbs-down", "eye", "search", "settings", "wrench", "tag", "pin", "bell", "globe",
        "message-square", "brain", "sparkles", "clipboard", "file-text", "folder", "graduation-cap", "hourglass",
        "party-popper", "flask-conical", "scale", "puzzle", "compass", "database", "terminal", "wallet",
        // END ICONS
    ]

    static let iconSet = Set(icons)
    static let colorSet = Set(colors)
}
