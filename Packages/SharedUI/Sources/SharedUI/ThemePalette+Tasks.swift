import SwiftUI
import ThemeKit

// The calendar, the board, the head of a table and the check boxes of tasks (docs/14). Each of them has the look it had
// before until a theme sets its token.

extension ThemePalette {
    /// The palette of a surface the theme colors itself (a lane, a card, an entry of the calendar, the head of a table),
    /// with texts that read on it; `nil` when the theme does not set `token`.
    public func ownSurface(_ token: ColorToken) -> ThemePalette? {
        resolved.sets(token) ? onSurface(token) : nil
    }

    /// The number of today in a calendar: on the accent, or on the color of the theme. The label is the one of the theme
    /// (white without it) when it reads on the fill at 4.5 : 1, else black or white.
    public var calendarToday: Pair {
        Pair(
            resolved.sets(.calendarTodayBG) ? resolved[.calendarTodayBG] : members.accent,
            label: resolved.sets(.calendarTodayFG) ? resolved[.calendarTodayFG] : .white, over: base)
    }

    /// The outline of a card of the board.
    public var cardBorder: Color { resolved.sets(.cardBorder) ? resolved[.cardBorder].color : border }

    /// The priority on a card of the board: the danger color until the theme sets `overdue.*`, then `syntax.priority`
    /// like in a list of tasks, when it reads on the card.
    public var cardPriority: Color { cardPriorityRGBA.color }

    var cardPriorityRGBA: RGBA {
        guard overdueChip != nil else { return members.dangerText }
        return Self.resolveForeground(on: base, candidates: [members.priority, members.dangerText])
    }

    /// The outline of an open check box: the color of the theme when it can be seen here, else the quiet color of the
    /// markers.
    public var checkboxBorder: Color {
        guard resolved.sets(.checkboxBorder) else { return faint }
        let own = resolved[.checkboxBorder].composited(over: base)
        return Contrast.ratio(own, base) >= Self.checkboxMinimum ? own.color : faint
    }

    /// The fill of a finished check box with its mark, which is the color of the page when it reads there; `nil` when the
    /// theme does not set it.
    public var checkboxDone: Pair? {
        guard resolved.sets(.checkboxDone) else { return nil }
        return Pair(resolved[.checkboxDone], label: resolved[.background].withAlpha(1), over: base)
    }

    /// As quiet as the marker of a list (`ContrastPair.schema2`).
    private static let checkboxMinimum = 2.4
}
