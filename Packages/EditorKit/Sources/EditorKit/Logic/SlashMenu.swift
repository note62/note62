import Foundation
import IconKit

/// A `/` that opens the menu of commands and what was typed behind it (docs/03, "Lomítkové menu").
public struct SlashContext: Equatable, Sendable {
    /// The range of the `/` and the word behind it (UTF-16).
    public var range: NSRange
    /// What was typed behind the `/`.
    public var query: String
    /// Nothing but blanks stands before the `/` on its line: the commands that make a block are offered. Behind
    /// text only the inline ones are.
    public var isLineStart: Bool

    public init(range: NSRange, query: String, isLineStart: Bool) {
        self.range = range
        self.query = query
        self.isLineStart = isLineStart
    }
}

/// A command of the slash menu.
public struct SlashItem: Equatable, Sendable, Identifiable {
    /// What happens after the text is inserted.
    public enum FollowUp: Equatable, Sendable {
        case none
        /// The date popover opens (the `@` that was inserted starts it).
        case date
        /// The list of colors of a badge opens.
        case badge
        /// The suggestions of `[[` open.
        case link
        /// The file picker of the attachments opens (the app asks how to insert the files).
        case attachment
    }

    /// The group of the menu the command stands in; the list shows a thin line between two groups.
    public enum Group: Int, Comparable, Sendable {
        case headings, lists, blocks, inserts, templates, usedBadges

        public static func < (lhs: Group, rhs: Group) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    public let id: String
    /// The name in English and in Czech: both are matched whatever the language of the app is.
    public let english: String
    public let czech: String
    /// More words that find the command (both languages, any case, with or without diacritics).
    public let keywords: [String]
    /// A command that makes a block: only at the start of a line.
    public let isBlock: Bool
    /// The icon of the row.
    public let symbol: AppIcon
    public let followUp: FollowUp
    public let group: Group

    /// The name of a template, for the command that inserts it.
    public let templateName: String?

    public init(
        id: String, english: String, czech: String, keywords: [String], isBlock: Bool, symbol: AppIcon,
        followUp: FollowUp, group: Group = .blocks, templateName: String? = nil
    ) {
        self.id = id
        self.english = english
        self.czech = czech
        self.keywords = keywords
        self.isBlock = isBlock
        self.symbol = symbol
        self.followUp = followUp
        self.group = group
        self.templateName = templateName
    }

    /// The name shown in the menu, from the localization resources (the language is negotiated by the bundle, so
    /// the first preferred language the app has wins, not just the first preferred one); English when missing.
    /// (`bundle` is the one the strings are read from: a language folder of the resources, in tests.)
    public func title() -> String { title(bundle: .module) }

    func title(bundle: Bundle) -> String {
        if let templateName {
            let format = bundle.localizedString(forKey: "slash.template", value: "Template: %@", table: nil)
            return String(format: format, templateName)
        }
        return bundle.localizedString(forKey: "slash." + id, value: english, table: nil)
    }
}

/// A command of the menu that depends on the vault: a template to insert.
public struct SlashTemplate: Equatable, Sendable {
    public var name: String
    public var path: String

    public init(name: String, path: String) {
        self.name = name
        self.path = path
    }
}

/// The slash menu (docs/03): when it opens, how typing filters it and the text a command inserts. Every function is
/// pure; the platform shows the list and applies the edit.
public enum SlashMenu {
    /// How many commands the list shows at most.
    public static let limit = 40
    /// The longest word that is searched: behind it the `/` was only a slash.
    public static let maxQueryLength = 24

    // MARK: Context

    /// The menu the caret is in, `nil` when it is not behind a `/` that opens it: the `/` stands at the start of
    /// the line or behind a blank (not in a word, a path or an address), and only letters and digits follow it.
    /// The caller does not ask in code, in a comment or in the frontmatter.
    public static func context(in text: NSString, caret: Int) -> SlashContext? {
        guard caret >= 1, caret <= text.length else { return nil }
        let parts = text.lineParts(at: caret)
        guard caret >= parts.content.location, caret <= NSMaxRange(parts.content) else { return nil }
        var start = caret
        while start > parts.content.location, isQueryCharacter(text.character(at: start - 1)) { start -= 1 }
        guard start > parts.content.location, text.character(at: start - 1) == 0x2F, caret - start <= maxQueryLength
        else { return nil }
        let slash = start - 1
        let before = text.substring(
            with: NSRange(location: parts.content.location, length: slash - parts.content.location))
        if let last = before.unicodeScalars.last, !(last == " " || last == "\t") { return nil }
        let isLineStart = before.allSatisfy { $0 == " " || $0 == "\t" }
        return SlashContext(
            range: NSRange(location: slash, length: caret - slash),
            query: text.substring(with: NSRange(location: start, length: caret - start)), isLineStart: isLineStart)
    }

    private static func isQueryCharacter(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar)
            || CharacterSet.nonBaseCharacters.contains(scalar)
    }

    // MARK: Commands

    private static func item(
        _ id: String, _ english: String, _ czech: String, _ symbol: AppIcon, _ group: SlashItem.Group = .blocks,
        block: Bool = true, followUp: SlashItem.FollowUp = .none, keywords: [String] = []
    ) -> SlashItem {
        SlashItem(
            id: id, english: english, czech: czech, keywords: keywords, isBlock: block, symbol: symbol,
            followUp: followUp, group: group)
    }

    public static let items: [SlashItem] = [
        item("h1", "Heading 1", "Nadpis 1", .heading1, .headings, keywords: ["h1", "title", "nadpis"]),
        item("h2", "Heading 2", "Nadpis 2", .heading2, .headings, keywords: ["h2", "title", "nadpis"]),
        item("h3", "Heading 3", "Nadpis 3", .heading3, .headings, keywords: ["h3", "title", "nadpis"]),
        item("task", "Task", "Úkol", .tasks, .lists, keywords: ["todo", "checkbox", "ukol"]),
        item("bullets", "List", "Seznam", .bulletList, .lists, keywords: ["bullet", "odrazky", "list"]),
        item("numbers", "Numbered list", "Číslovaný seznam", .numberedList, .lists, keywords: ["ordered", "cisla"]),
        item("quote", "Quote", "Citace", .quote, keywords: ["blockquote"]),
        item("callout-note", "Callout: note", "Callout: poznámka", .edit, keywords: ["callout", "note"]),
        item("callout-info", "Callout: info", "Callout: informace", .info, keywords: ["callout", "info", "informace"]),
        item("callout-tip", "Callout: tip", "Callout: tip", .tip, keywords: ["callout", "hint"]),
        item(
            "callout-success", "Callout: success", "Callout: hotovo", .checkCircle,
            keywords: ["callout", "done", "check", "hotovo"]),
        item(
            "callout-question", "Callout: question", "Callout: otázka", .help,
            keywords: ["callout", "help", "faq", "otazka"]),
        item(
            "callout-warning", "Callout: warning", "Callout: varování", .alert,
            keywords: ["callout", "caution", "varovani"]),
        item(
            "callout-danger", "Callout: danger", "Callout: nebezpečí", .danger, keywords: ["callout", "error"]),
        item("callout-bug", "Callout: bug", "Callout: chyba", .bug, keywords: ["callout", "bug", "chyba"]),
        item(
            "callout-example", "Callout: example", "Callout: příklad", .bulletList,
            keywords: ["callout", "example", "priklad"]),
        item("callout-quote", "Callout: quote", "Callout: citát", .quote, keywords: ["callout", "cite", "citat"]),
        item(
            "callout-you", "Callout: you", "Callout: ty", .user, keywords: ["callout", "you", "ty", "user", "uzivatel"]),
        item("callout-agent", "Callout: agent", "Callout: agent", .agent, keywords: ["callout", "agent", "ai", "bot"]),
        item(
            "callout-custom", "Callout: custom name…", "Callout: vlastní název…", .editLine,
            keywords: ["callout", "custom", "vlastni", "nazev", "name"]),
        item("table", "Table", "Tabulka", .table, keywords: ["grid"]),
        item(
            "code", "Code block", "Kódový blok", .codeBlock, keywords: ["fence", "kod"]),
        item(
            "mermaid", "Mermaid diagram", "Diagram Mermaid", .diagram, keywords: ["graf"]
        ),
        item(
            "plantuml", "PlantUML diagram", "Diagram PlantUML", .plantuml,
            keywords: ["uml", "diagram", "graf"]),
        item("math", "Math", "Matematika", .math, keywords: ["latex", "katex", "rovnice", "equation"]),
        item("divider", "Divider", "Oddělovač", .minus, keywords: ["rule", "hr", "cara", "line"]),
        item("toc", "Table of contents", "Obsah", .outline, keywords: ["toc", "osnova"]),
        item(
            "date", "Today's date", "Dnešní datum", .calendar, .inserts, block: false, followUp: .date,
            keywords: ["datum", "date"]),
        item(
            "badge", "Badge", "Štítek", .tag, .inserts, block: false, followUp: .badge,
            keywords: ["stitek", "label", "chip"]),
        item(
            "link", "Link to a note", "Odkaz na poznámku", .link, .inserts, block: false, followUp: .link,
            keywords: ["wikilink", "odkaz"]),
        item(
            "attachment", "Attachment…", "Příloha…", .attachment, .inserts, block: false, followUp: .attachment,
            keywords: ["priloha", "soubor", "obrazek", "pdf", "attachment", "file", "image"]),
    ]

    /// The commands that match `query` (names and keywords in both languages, without regard to case and
    /// diacritics, by the start of a word), in the order of the menu: those whose name starts with the query come
    /// first. `templates` add one command each (`Template: name`), when there are any.
    public static func items(
        matching query: String, isLineStart: Bool, templates: [SlashTemplate] = []
    ) -> [SlashItem] {
        let needle = fold(query)
        var pool = items.filter { isLineStart || !$0.isBlock }
        if isLineStart {
            pool += templates.map { template in
                SlashItem(
                    id: "template:" + template.path, english: "Template: " + template.name,
                    czech: "Šablona: " + template.name, keywords: ["template", "sablona"], isBlock: true,
                    symbol: .noteAdd, followUp: .none, group: .templates,
                    templateName: template.name)
            }
        }
        guard !needle.isEmpty else { return Array(pool.prefix(limit)) }
        var starts: [SlashItem] = []
        var others: [SlashItem] = []
        for item in pool {
            let names = [fold(item.english), fold(item.czech)]
            if names.contains(where: { $0.hasPrefix(needle) }) {
                starts.append(item)
            } else if (names + item.keywords.map(fold)).contains(where: { wordStarts($0, with: needle) }) {
                others.append(item)
            }
        }
        return Array((starts + others).prefix(limit))
    }

    /// The positions in `items` that a thin line is drawn before: where the group changes. Only when the list is
    /// ordered by group (a filter can put a keyword match before a name match); otherwise there are none, a line
    /// there would divide what belongs together. A command without a group (`nil`) never gets one.
    public static func separators(in groups: [SlashItem.Group?]) -> Set<Int> {
        let known = groups.compactMap { $0 }
        guard known.count == groups.count, zip(known, known.dropFirst()).allSatisfy({ $0 <= $1 }) else { return [] }
        return Set(known.indices.dropFirst().filter { known[$0] != known[$0 - 1] })
    }

    /// Lower case without diacritics.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    private static func wordStarts(_ text: String, with needle: String) -> Bool {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { $0.hasPrefix(needle) }
    }

    // MARK: Edit

    /// The edit that puts `item` in place of the `/` and what was typed behind it. The caret goes where the text
    /// is to be written. `templateText` is the text of a template item (`template:…`).
    public static func edit(
        accepting item: SlashItem, in context: SlashContext, templateText: String? = nil
    ) -> TextEdit {
        let (text, caret) = insertion(for: item.id, templateText: templateText)
        let location = context.range.location
        return TextEdit(
            range: context.range, replacement: text, selection: NSRange(location: location + caret, length: 0))
    }

    /// What a command writes: the text before the caret and the text behind it.
    private static let writing: [String: (before: String, after: String)] = [
        "h1": ("# ", ""), "h2": ("## ", ""), "h3": ("### ", ""),
        "task": ("- [ ] ", ""), "bullets": ("- ", ""), "numbers": ("1. ", ""), "quote": ("> ", ""),
        "callout-note": ("> [!note]\n> ", ""), "callout-tip": ("> [!tip]\n> ", ""),
        "callout-info": ("> [!info]\n> ", ""), "callout-success": ("> [!success]\n> ", ""),
        "callout-question": ("> [!question]\n> ", ""), "callout-bug": ("> [!bug]\n> ", ""),
        "callout-example": ("> [!example]\n> ", ""), "callout-quote": ("> [!quote]\n> ", ""),
        "callout-warning": ("> [!warning]\n> ", ""), "callout-danger": ("> [!danger]\n> ", ""),
        "callout-you": ("> [!you]\n> ", ""), "callout-agent": ("> [!agent]\n> ", ""),
        // the caret goes into the name: `> [!‸]`
        "callout-custom": ("> [!", "]\n> "),
        "table": ("| ", " |  |\n| --- | --- |\n|  |  |"),
        "code": ("```\n", "\n```"), "mermaid": ("```mermaid\n", "\n```"),
        "plantuml": ("```plantuml\n@startuml\n", "\n@enduml\n```"), "math": ("$$\n", "\n$$"),
        "divider": ("---\n", ""), "toc": ("${toc}\n", ""),
        "date": ("@", ""), "link": ("[[", "]]"), "badge": ("[", "]{.badge .gray}"),
    ]

    /// The text of a command and the caret in it (UTF-16 offset).
    static func insertion(for id: String, templateText: String?) -> (text: String, caret: Int) {
        if let written = writing[id] {
            return (written.before + written.after, (written.before as NSString).length)
        }
        let text = id.hasPrefix("template:") ? (templateText ?? "") : ""
        return (text, (text as NSString).length)
    }
}
