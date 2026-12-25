import Foundation
import IconKit

/// A `[[` the caret is in: what is being typed and what a suggestion replaces (docs/03, "Našeptávání").
public struct LinkCompletionContext: Equatable, Sendable {
    public enum Stage: Equatable, Sendable {
        /// The name of a note (or a file, for an embed) is being typed.
        case note
        /// After `#`: a heading of `note`.
        case heading(note: String)
        /// After `#^`: a block of `note`.
        case block(note: String)
        /// After `every ` in a task: the recurrence (`TokenCompletion`).
        case recurrence
        /// After `#`: an existing tag (`TokenCompletion`).
        case tag
        /// After a `/` that opens the menu of commands (`SlashMenu`).
        case slash
        /// After the `.` of a class in the braces of a callout, `> [!tip]{.` (`CalloutCompletion`).
        case calloutClass
        /// An item of a directive line of a table (`TableDirectiveCompletion`).
        case tableDirective
        /// Behind `[text]{`: the color of a badge (`BadgeCompletion`).
        case badge
    }

    /// What follows the part that is replaced.
    public enum Trailing: Equatable, Sendable {
        /// Nothing that closes the link: `]]` is added.
        case open
        /// `]]` follows already.
        case closing
        /// `|` follows (the text of the link): the link continues.
        case alias
    }

    public var stage: Stage
    /// `![[`: files are offered besides notes.
    public var isEmbed: Bool
    /// What was typed in this stage (before the caret).
    public var query: String
    /// UTF-16 range in the text that the chosen suggestion replaces.
    public var range: NSRange
    public var trailing: Trailing

    public init(stage: Stage, isEmbed: Bool, query: String, range: NSRange, trailing: Trailing) {
        self.stage = stage
        self.isEmbed = isEmbed
        self.query = query
        self.range = range
        self.trailing = trailing
    }
}

/// One line of the suggestions.
public struct LinkSuggestion: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable {
        case note
        case attachment
        case heading
        case block
        /// The note named by the query does not exist; accepting it creates it.
        case create
        case recurrence
        case tag
        /// A command of the slash menu; `insertText` is its id.
        case command
        /// A color of a badge; `insertText` is the name of the color.
        case badgeColor
        /// A badge the vault uses already, offered by the slash menu; `insertText` is its text.
        case usedBadge(BadgeColor)
        /// Removes a badge (keeps its text).
        case badgeRemove
        /// A color or an icon in the braces of a callout; `insertText` is its name.
        case calloutClass
        /// An item of a directive line of a table; `insertText` is the item.
        case tableDirective
    }

    public var kind: Kind
    /// What the row shows.
    public var title: String
    /// The folder of a note, the alias that matched, the text of a block.
    public var detail: String?
    /// What goes into the link in place of the query.
    public var insertText: String
    /// The icon of the row, when it is not the one of its kind.
    public var symbol: AppIcon?
    /// The group of a command of the slash menu; the list draws a line where it changes.
    public var group: SlashItem.Group?

    public var id: String { "\(kind)|\(insertText)|\(detail ?? "")" }

    public init(
        kind: Kind,
        title: String,
        detail: String? = nil,
        insertText: String? = nil,
        symbol: AppIcon? = nil,
        group: SlashItem.Group? = nil
    ) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.insertText = insertText ?? title
        self.symbol = symbol
        self.group = group
    }
}

public enum LinkCompletion {
    /// The completion the caret is in, `nil` when it is not inside an open `[[`. The line must be plain text:
    /// the caller does not ask in code or frontmatter.
    public static func context(in text: NSString, caret: Int) -> LinkCompletionContext? {
        guard caret >= 0, caret <= text.length else { return nil }
        let line = text.lineParts(at: caret).content
        guard caret >= line.location, caret <= NSMaxRange(line) else { return nil }
        let before = text.substring(with: NSRange(location: line.location, length: caret - line.location)) as NSString
        let opening = before.range(of: "[[", options: .backwards)
        guard opening.location != NSNotFound else { return nil }
        let typed = before.substring(from: NSMaxRange(opening)) as NSString
        guard typed.rangeOfCharacter(from: CharacterSet(charactersIn: "[]|\n")).location == NSNotFound else {
            return nil
        }
        let isEmbed = opening.location > 0 && before.character(at: opening.location - 1) == 0x21  // "!"
        let start = line.location + NSMaxRange(opening)
        // What follows the caret up to the end of the part: the part is replaced as a whole.
        let rest = text.substring(with: NSRange(location: caret, length: NSMaxRange(line) - caret)) as NSString
        let stop = rest.rangeOfCharacter(from: CharacterSet(charactersIn: "[]|#"))
        let afterLength = stop.location == NSNotFound ? rest.length : stop.location
        let following = stop.location == NSNotFound ? "" : rest.substring(from: stop.location)
        let trailing: LinkCompletionContext.Trailing =
            following.hasPrefix("]]") ? .closing : (following.hasPrefix("|") ? .alias : .open)

        var stage = LinkCompletionContext.Stage.note
        var query = typed as String
        var location = start
        let hash = typed.range(of: "#")
        if hash.location != NSNotFound {
            let note = typed.substring(to: hash.location).trimmingCharacters(in: .whitespaces)
            let tail = typed.substring(from: NSMaxRange(hash)) as NSString
            if tail.hasPrefix("^") {
                stage = .block(note: note)
                query = tail.substring(from: 1)
                location = start + NSMaxRange(hash) + 1
            } else {
                stage = .heading(note: note)
                query = tail as String
                location = start + NSMaxRange(hash)
            }
        }
        let length = caret - location + afterLength
        guard length >= 0 else { return nil }
        return LinkCompletionContext(
            stage: stage, isEmbed: isEmbed, query: query, range: NSRange(location: location, length: length),
            trailing: trailing)
    }

    /// The edit that puts `suggestion` into the link: the part that was typed is replaced, `]]` is added when
    /// the link is not closed, and the caret goes behind the link.
    public static func edit(accepting suggestion: LinkSuggestion, in context: LinkCompletionContext) -> TextEdit {
        let insert = suggestion.insertText
        let length = (insert as NSString).length
        // `every …` and `#tag` are not links: the typed part is replaced and nothing is added.
        let isPlainInsertion: Bool = [.recurrence, .tag, .slash, .calloutClass, .tableDirective].contains(context.stage)
        if isPlainInsertion {
            return TextEdit(
                range: context.range, replacement: insert,
                selection: NSRange(location: context.range.location + length, length: 0))
        }
        switch context.trailing {
        case .open:
            return TextEdit(
                range: context.range, replacement: insert + "]]",
                selection: NSRange(location: context.range.location + length + 2, length: 0))
        case .closing:
            return TextEdit(
                range: context.range, replacement: insert,
                selection: NSRange(location: context.range.location + length + 2, length: 0))
        case .alias:
            return TextEdit(
                range: context.range, replacement: insert,
                selection: NSRange(location: context.range.location + length, length: 0))
        }
    }
}
