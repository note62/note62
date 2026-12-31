import Foundation
import IconKit
import Observation
import ThemeKit

// What the list of suggestions shows and where it sits, shared by the Mac and iOS editors (docs/03).

/// The state of the list of suggestions.
@MainActor
@Observable
final class CompletionPopupModel {
    var suggestions: [LinkSuggestion] = []
    var selected = 0
    /// The radii of the theme of the editor.
    var corners = ThemeStyle.Corners.standard
    @ObservationIgnored var onAccept: (Int) -> Void = { _ in }

    /// The rows a thin line is drawn above (the groups of the slash menu). A line is not a row: the selection and
    /// the clicks only know suggestions, so ↑ ↓ and the mouse skip it.
    var separators: Set<Int> { SlashMenu.separators(in: suggestions.map(\.group)) }

    func move(by offset: Int) {
        guard !suggestions.isEmpty else { return }
        selected = (selected + offset + suggestions.count) % suggestions.count
    }

    /// Shows `rows`; the selection stays only when the first row is the same (the user typed on).
    func show(_ rows: [LinkSuggestion], keepingSelection: Bool = true) {
        let keep = keepingSelection && suggestions.first == rows.first
        suggestions = rows
        if !keep || selected >= rows.count { selected = 0 }
    }
}

extension LinkSuggestion {
    /// The icon of the row; `nil` for none.
    var rowSymbol: AppIcon? {
        if let symbol { return symbol }
        return switch kind {
        case .note: .note
        case .attachment: .attachment
        case .heading: .number
        case .block: .quote
        case .create: .add
        case .recurrence: .sync
        case .tag: .number
        case .command: .slash
        case .badgeColor, .usedBadge: .circleFilled
        case .badgeRemove: .trash
        case .calloutClass, .tableDirective: nil
        }
    }

    /// The color of a row that is drawn as the chip of a badge.
    var chipColor: BadgeColor? {
        switch kind {
        case .badgeColor: BadgeColor(rawValue: insertText)
        case .usedBadge(let color): color
        default: nil
        }
    }

    /// The rows of the list of colors of a badge: the seven colors and "Remove Badge".
    static func badgeRows(bundle: Bundle = .module) -> [LinkSuggestion] {
        var rows = BadgeColor.allCases.map { color in
            LinkSuggestion(
                kind: .badgeColor,
                title: bundle.localizedString(forKey: "badge.\(color.rawValue)", value: nil, table: nil),
                insertText: color.rawValue)
        }
        rows.append(
            LinkSuggestion(
                kind: .badgeRemove, title: bundle.localizedString(forKey: "badge.remove", value: nil, table: nil),
                insertText: "remove"))
        return rows
    }
}

extension CompletionPopupModel {
    /// The sentence VoiceOver is told about `rows`.
    static func announcement(of rows: [LinkSuggestion], bundle: Bundle = .module) -> String? {
        guard let first = rows.first else { return nil }
        let format = bundle.localizedString(forKey: "completion.count", value: nil, table: nil)
        let count = String.localizedStringWithFormat(format, rows.count)
        return "\(count): \(first.title)"
    }

    /// The list was closed.
    func clear() {
        suggestions = []
        selected = 0
    }
}

extension LinkCompletionContext {
    /// Whether the caret is still in the same completion, so that the list of `self` may stay.
    func continues(in now: LinkCompletionContext) -> Bool {
        now.stage == stage && now.range.location == range.location
    }
}

/// The height of the list and the place of the popup at the caret.
enum SuggestionListLayout {
    /// The height of the rows with their group lines, at most `maxHeight` (but never less than one row).
    static func height(
        rows: Int, separators: Set<Int>, rowHeight: CGFloat, separatorHeight: CGFloat, maxHeight: CGFloat
    ) -> CGFloat {
        let lines = separators.filter { $0 > 0 && $0 < rows }.count
        let content = CGFloat(rows) * rowHeight + CGFloat(lines) * separatorHeight
        return min(content, max(rowHeight, maxHeight))
    }

    /// The popup of `size` (`size.height` is what it would take) under the caret, above it when there is more
    /// room there; it never leaves `visible` sideways and is cut to the room it has.
    static func popupFrame(caret: CGRect, visible: CGRect, size: CGSize, margin: CGFloat = 8) -> CGRect {
        let width = min(size.width, max(0, visible.width - 2 * margin))
        let below = visible.maxY - caret.maxY - 2
        let above = caret.minY - visible.minY - 2
        let isBelow = size.height <= below || below >= above
        let height = min(size.height, max(0, isBelow ? below : above))
        let x = min(max(visible.minX + margin, caret.minX), max(visible.minX + margin, visible.maxX - width - margin))
        let y = isBelow ? caret.maxY + 2 : caret.minY - height - 2
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
