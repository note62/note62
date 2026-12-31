/// The surfaces of the preview a theme may color itself: the head of a table, a lane and a card of the board, an entry of
/// the calendar. The texts, links, chips and check boxes in them use the general variables, so a rule for the surface
/// gives those the values that read on it, as `ThemePalette.ownSurface` does in the app.
extension ThemeCSS {
    /// The rules for the surfaces the theme colors, for the page to apply after its own stylesheet; empty when it colors
    /// none of them (or does not define `appearance`).
    public static func surfaceRules(_ theme: Theme, appearance: Appearance, accent: RGBA? = nil) -> String {
        guard let tokens = theme.resolved(appearance, accent: theme.readableAccent(accent, in: appearance)) else {
            return ""
        }
        let page = tokens[.background].withAlpha(1)
        func fill(_ token: ColorToken, over ground: RGBA) -> RGBA { tokens[token].composited(over: ground) }
        var rules: [String] = []
        func add(_ element: String, _ ground: RGBA) {
            // One class: a rule of the stylesheet for a done task in a card still wins.
            let variables = surfaceVariables(tokens, on: ground, page: page)
            rules.append("\(element) { color: var(--n62-text); \(variables.joined(separator: " ")) }")
        }
        if tokens.sets(.tableHeadBG) { add("th", fill(.tableHeadBG, over: page)) }
        let lane = fill(.kanbanLaneBG, over: page)
        if tokens.sets(.kanbanLaneBG) { add(".view-lane", lane) }
        // A card lies on the lane: it needs its own values when either of them is colored.
        if tokens.sets(.cardBG) || tokens.sets(.kanbanLaneBG) { add(".view-card", fill(.cardBG, over: lane)) }
        if tokens.sets(.calendarEntryBG) { add(".view-entry", fill(.calendarEntryBG, over: page)) }
        return rules.joined(separator: "\n")
    }

    /// The mark of a finished check box and the number of today, when the theme colors what they lie on: the color of the
    /// theme when it reads there, else black or white.
    static func labelVariables(_ tokens: ResolvedTokens) -> [String] {
        let page = tokens[.background].withAlpha(1)
        var lines: [String] = []
        if tokens.sets(.checkboxDone) {
            let mark = readable([page], on: [tokens[.checkboxDone].composited(over: page)])
            lines.append("--n62-checkbox-mark: \(mark.css);")
        }
        if tokens.sets(.calendarTodayBG) || tokens.sets(.calendarTodayFG) {
            let number = readable([tokens[.calendarTodayFG]], on: [tokens[.calendarTodayBG].composited(over: page)])
            lines.append("\(ColorToken.calendarTodayBG.cssName): \(tokens[.calendarTodayBG].css);")
            lines.append("\(ColorToken.calendarTodayFG.cssName): \(number.css);")
        }
        return lines
    }

    private static func surfaceVariables(_ tokens: ResolvedTokens, on ground: RGBA, page: RGBA) -> [String] {
        // The colors of the stylesheet that are no tokens (`--n62-danger`, `.chip-priority`).
        let sheetDanger = RGBA(hex: tokens.appearance == .dark ? "#FF6B63" : "#C4251D") ?? tokens[.stateDangerText]
        let danger = tokens.sets(.stateDangerText) ? tokens[.stateDangerText] : sheetDanger
        let ownsChips = tokens.sets(.overdueBG) || tokens.sets(.overdueFG)
        let priority = ownsChips ? tokens[.syntaxPriority] : RGBA(hex: "#B25E00") ?? tokens[.syntaxPriority]
        // The mark of a finished check box lies on `checkbox.done`, or on the accent as this surface has it.
        func mark(accent: RGBA) -> RGBA {
            let done = tokens.sets(.checkboxDone) ? tokens[.checkboxDone] : accent
            return readable([page, ground], on: [done.composited(over: ground)])
        }
        let ownMark = tokens.sets(.checkboxDone) ? mark(accent: tokens[.accent]) : page
        var colors: [(name: String, color: RGBA)] = [
            ("text", tokens[.text]), ("text-muted", tokens[.textMuted]), ("accent", tokens[.accent]),
            ("danger", danger), ("chip-priority", priority), ("chrome", tokens[.chrome]), ("code-bg", tokens[.codeBG]),
            ("tag-fg", tokens[.tagFG]), ("checkbox-mark", ownMark),
        ]
        let outline = tokens.sets(.checkboxBorder) ? tokens[.checkboxBorder] : nil
        if let outline { colors.append(("checkbox-border", outline)) }
        // A card of the color of the page, on a colored lane, takes the values of the page back.
        if ground != page {
            let ink = readable([tokens[.text]], on: [ground])
            // The ground of a chip and of code. Everything has to read on it as well.
            let chip = [0.08, 0.05, 0.02].map { ink.withAlpha($0).composited(over: ground) }
                .first { Contrast.ratio(ink, $0) >= Contrast.aaNormalText }
            let grounds = [ground, chip ?? ground]
            let faded = [0.7, 0.85].map { ink.withAlpha($0).composited(over: ground) }
            let muted = readable([tokens[.textMuted]] + faded + [ink], on: grounds)
            func own(_ color: RGBA) -> RGBA { readable([color, ink], on: grounds) }
            let tag = tokens[.tagBG].composited(over: ground)
            colors = [
                ("text", ink), ("text-muted", muted), ("accent", own(tokens[.accent])), ("danger", own(danger)),
                ("chip-priority", own(priority)), ("chrome", grounds[1]), ("code-bg", grounds[1]),
                ("tag-fg", readable([tokens[.tagFG], ink], on: [tag])),
                ("checkbox-mark", mark(accent: own(tokens[.accent]))),
            ]
            if let outline {
                let drawn = outline.composited(over: ground)
                colors.append(("checkbox-border", Contrast.ratio(drawn, ground) >= 2.4 ? outline : muted))
            }
        }
        return colors.map { "--n62-\($0.name): \($0.color.css);" }
    }

    /// The first of `candidates` that reads as small text on all of `grounds`, else black or white.
    private static func readable(_ candidates: [RGBA], on grounds: [RGBA]) -> RGBA {
        func ratio(_ color: RGBA) -> Double {
            grounds.map { Contrast.ratio(color.composited(over: $0), $0) }.min() ?? 1
        }
        if let own = candidates.first(where: { ratio($0) >= Contrast.aaNormalText }) { return own }
        return ratio(.white) >= ratio(.black) ? .white : .black
    }
}
