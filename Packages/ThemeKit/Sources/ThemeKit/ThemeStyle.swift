/// The measures and shapes of a theme (`style` in `theme.json`, docs/14). They are shared by the light and the dark
/// appearance, so that switching between them moves nothing. Every property starts with the look the app had before
/// themes could change it: a theme without `style` looks as it always did.
///
/// A theme only chooses from what is here. It cannot move, reorder or hide a control. What the window needs at run
/// time (a narrow window, larger text, Increase Contrast) wins over these values.
public struct ThemeStyle: Sendable, Equatable {
    /// How the active item of the ribbon, of the rail of the iPad and of the bottom bar of the iPhone is marked: a tile, a
    /// stripe at the edge, the color only, or a tile from edge to edge (the bottom bar keeps the usual tile).
    public enum RibbonItem: String, Sendable, CaseIterable { case tile, stripe, plain, full }
    /// Where the band at the top of the window starts: over the ribbon, or beside it.
    public enum ToolbarStart: String, Sendable, CaseIterable { case rail, sidebar }
    /// One band under the whole window, one band beside the ribbon, or a part under each panel in its colors.
    public enum StatusBar: String, Sendable, CaseIterable { case full, besideRibbon, panels }
    /// The selected row: a tile, a tile with a stripe at the leading edge, or a band over the whole width.
    public enum Selection: String, Sendable, CaseIterable { case tile, stripe, full }
    /// The active tab.
    public enum Tab: String, Sendable, CaseIterable { case sheet, underline, pill }
    /// The scale of the radii.
    public enum Corners: String, Sendable, CaseIterable { case square, small, standard, round }
    /// The lines between the parts of the window.
    public enum Lines: String, Sendable, CaseIterable { case none, hairline, strong }
    /// The buttons that are not prominent.
    public enum Button: String, Sendable, CaseIterable { case outline, soft }
    /// The button for a new note or a new task: as its neighbors, or in the prominent color.
    public enum NewButton: String, Sendable, CaseIterable { case plain, filled }
    /// The chips of dates and tags: the shape each place has, or a capsule everywhere.
    public enum Chips: String, Sendable, CaseIterable { case rounded, capsule }
    /// The callouts of a note.
    public enum Callout: String, Sendable, CaseIterable { case frame, stripe }
    /// The thickness of the lines of the icons.
    public enum IconLines: String, Sendable, CaseIterable { case thin, standard, bold }

    /// The ribbon of the Mac. The measures are in points and hold while the labels are shown.
    public struct Ribbon: Sendable, Equatable {
        public static let widthRange = 64.0...120.0
        public static let labelSizeRange = 10.0...12.0
        public static let iconSizeRange = 16.5...20.0

        public var width = 64.0
        public var labelSize = 10.0
        public var iconSize = 16.5
        public var item = RibbonItem.tile

        public init() {}
    }

    public static let rowHeightRange = 22.0...28.0

    /// The look without a `style`.
    public static let standard = ThemeStyle()

    public var ribbon = Ribbon()
    public var toolbarStart = ToolbarStart.rail
    public var statusBar = StatusBar.full
    public var selection = Selection.tile
    public var tab = Tab.sheet
    public var corners = Corners.standard
    public var lines = Lines.hairline
    public var button = Button.outline
    public var newButton = NewButton.plain
    public var chips = Chips.rounded
    public var callout = Callout.frame
    public var iconLines = IconLines.standard
    /// The height of a row in the left panel of the Mac, in points; a row still grows with larger text.
    public var rowHeight = 24.0

    public init() {}
}

/// Reads `style`. A value outside its range is an error, not a clamped number: the author learns about it, and a
/// range that changes later never changes a theme silently.
enum ThemeStyleParser {
    private static let keys: Set<String> = [
        "ribbon", "toolbar", "statusBar", "selection", "tab", "corners", "lines", "button", "newButton", "chips",
        "callout", "iconLines", "rowHeight",
    ]

    static func parse(_ value: JSONValue, path: String, issues: inout Issues) -> ThemeStyle {
        var style = ThemeStyle()
        guard let object = members(value, allowed: keys, path: path, issues: &issues) else { return style }
        if let value = object["ribbon"] { parseRibbon(value, path: path + ".ribbon", into: &style, issues: &issues) }
        if let value = object["toolbar"] {
            let toolbar = members(value, allowed: ["from"], path: path + ".toolbar", issues: &issues)
            read(toolbar?["from"], path: path + ".toolbar.from", into: &style.toolbarStart, issues: &issues)
        }
        read(object["statusBar"], path: path + ".statusBar", into: &style.statusBar, issues: &issues)
        read(object["selection"], path: path + ".selection", into: &style.selection, issues: &issues)
        read(object["tab"], path: path + ".tab", into: &style.tab, issues: &issues)
        read(object["corners"], path: path + ".corners", into: &style.corners, issues: &issues)
        read(object["lines"], path: path + ".lines", into: &style.lines, issues: &issues)
        read(object["button"], path: path + ".button", into: &style.button, issues: &issues)
        read(object["newButton"], path: path + ".newButton", into: &style.newButton, issues: &issues)
        read(object["chips"], path: path + ".chips", into: &style.chips, issues: &issues)
        read(object["callout"], path: path + ".callout", into: &style.callout, issues: &issues)
        read(object["iconLines"], path: path + ".iconLines", into: &style.iconLines, issues: &issues)
        read(
            object["rowHeight"], in: ThemeStyle.rowHeightRange, path: path + ".rowHeight", into: &style.rowHeight,
            issues: &issues)
        return style
    }

    private static func parseRibbon(
        _ value: JSONValue, path: String, into style: inout ThemeStyle, issues: inout Issues
    ) {
        let allowed: Set<String> = ["width", "labelSize", "iconSize", "item"]
        guard let object = members(value, allowed: allowed, path: path, issues: &issues) else { return }
        typealias Ribbon = ThemeStyle.Ribbon
        read(
            object["width"], in: Ribbon.widthRange, path: path + ".width", into: &style.ribbon.width, issues: &issues)
        read(
            object["labelSize"], in: Ribbon.labelSizeRange, path: path + ".labelSize", into: &style.ribbon.labelSize,
            issues: &issues)
        read(
            object["iconSize"], in: Ribbon.iconSizeRange, path: path + ".iconSize", into: &style.ribbon.iconSize,
            issues: &issues)
        read(object["item"], path: path + ".item", into: &style.ribbon.item, issues: &issues)
    }

    private static func members(
        _ value: JSONValue, allowed: Set<String>, path: String, issues: inout Issues
    ) -> JSONObject? {
        guard case .object(let object) = value else {
            issues.add(path, "expected an object, found \(value.kind)")
            return nil
        }
        reportUnknownKeys(object, allowed: allowed, path: path, issues: &issues)
        return object
    }

    /// A number of `range`; a missing one keeps the default.
    private static func read(
        _ value: JSONValue?, in range: ClosedRange<Double>, path: String, into target: inout Double,
        issues: inout Issues
    ) {
        guard let value else { return }
        let expected = "expected \(text(range.lowerBound)) to \(text(range.upperBound))"
        guard case .number(let number) = value else {
            issues.add(path, "\(expected), found \(value.kind)")
            return
        }
        guard range.contains(number) else {
            issues.add(path, "\(expected), found \(text(number))")
            return
        }
        target = number
    }

    /// One of the words of `Choice`; a missing one keeps the default.
    private static func read<Choice: RawRepresentable & CaseIterable>(
        _ value: JSONValue?, path: String, into target: inout Choice, issues: inout Issues
    ) where Choice.RawValue == String {
        guard let value else { return }
        let expected = "expected one of " + Choice.allCases.map(\.rawValue).joined(separator: ", ")
        guard case .string(let word) = value else {
            issues.add(path, "\(expected), found \(value.kind)")
            return
        }
        guard let choice = Choice(rawValue: word) else {
            issues.add(path, "\(expected), found \(quoted(word))")
            return
        }
        target = choice
    }

    /// `64` rather than `64.0`.
    private static func text(_ number: Double) -> String {
        let text = "\(number)"
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }
}
