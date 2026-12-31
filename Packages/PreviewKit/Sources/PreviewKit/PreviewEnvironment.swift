import Foundation

/// Where a `[[wikilink]]` or `![[embed]]` target points. The host resolves links from its index (rules in
/// docs/02); the page never searches the vault.
public struct PreviewLinkTarget: Sendable, Hashable {
    /// Vault-relative path of the file.
    public var path: String
    /// The target name matched several files at the same distance; the link is shown as ambiguous.
    public var isAmbiguous: Bool

    public init(path: String, isAmbiguous: Bool = false) {
        self.path = path
        self.isAmbiguous = isAmbiguous
    }

    var json: Any {
        isAmbiguous ? ["path": path, "ambiguous": true] as [String: Any] : path
    }
}

/// One task of a ```` ```tasks ```` block, as the host computed it from the index.
public struct PreviewTaskItem: Sendable, Hashable {
    /// `open`, `progress`, `done`, `cancelled` or `postponed`.
    public var state: String
    public var text: String
    /// The note of the task, its 0-based line and the line as the index knew it. Without a path the circle does nothing.
    public var path: String?
    public var line: Int
    public var source: String
    /// Title of the note, for the link to it.
    public var note: String
    /// The due date as it is shown (`2026-12-11 09:30`) and whether it is before today.
    public var due: String?
    public var isOverdue: Bool
    /// 0 for none, 1 to 3 for `!` to `!!!`.
    public var priority: Int
    /// The recurrence as written (`every week`).
    public var repeatText: String?
    /// `2/5` when the task has subtasks.
    public var subtasks: String?
    /// The heading of the group the task is in (`Overdue`, a day ...); the page starts a list at every change.
    public var group: String
    /// What the circle is for a screen reader.
    public var label: String

    public init(
        state: String, text: String, path: String? = nil, line: Int = 0, source: String = "", note: String = "",
        due: String? = nil, isOverdue: Bool = false, priority: Int = 0, repeatText: String? = nil,
        subtasks: String? = nil, group: String = "", label: String = ""
    ) {
        self.state = state
        self.text = text
        self.path = path
        self.line = line
        self.source = source
        self.note = note
        self.due = due
        self.isOverdue = isOverdue
        self.priority = priority
        self.repeatText = repeatText
        self.subtasks = subtasks
        self.group = group
        self.label = label
    }

    var json: [String: Any] {
        var result: [String: Any] = ["state": state, "text": text, "group": group]
        if let path {
            result["path"] = path
            result["line"] = line
            result["source"] = source
            result["note"] = note
        }
        if let due {
            result["due"] = due
            result["overdue"] = isOverdue
        }
        if priority > 0 { result["priority"] = priority }
        if let repeatText { result["repeat"] = repeatText }
        if let subtasks { result["subtasks"] = subtasks }
        if !label.isEmpty { result["label"] = label }
        return result
    }
}

/// What a ```` ```tasks ```` block shows: the tasks of its query, or why the query is wrong.
public struct PreviewTaskView: Sendable, Hashable {
    public var items: [PreviewTaskItem]
    public var error: String?

    public init(items: [PreviewTaskItem] = [], error: String? = nil) {
        self.items = items
        self.error = error
    }

    /// The key of a block in `PreviewEnvironment.taskViews`: its non-empty lines, trimmed, joined by a line feed
    /// (the page computes the same from the text of the block).
    public static func key(forBlock content: String) -> String {
        var lines: [String] = []
        var line = String.UnicodeScalarView()
        func flush() {
            let trimmed = String(line).trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { lines.append(trimmed) }
            line = String.UnicodeScalarView()
        }
        var previousWasReturn = false
        for scalar in content.unicodeScalars {
            if scalar == "\n" {
                if !previousWasReturn { flush() }
                previousWasReturn = false
            } else if scalar == "\r" {
                flush()
                previousWasReturn = true
            } else {
                line.append(scalar)
                previousWasReturn = false
            }
        }
        flush()
        return lines.joined(separator: "\n")
    }

    var json: [String: Any] {
        if let error { return ["error": error] }
        return ["items": items.map(\.json)]
    }
}

/// Everything the page needs besides the text of the note. Changing it re-renders the whole note; a text
/// edit alone never does.
public struct PreviewEnvironment: Sendable, Equatable {
    /// Link target as written in the note (`Note name`, without `#fragment` and `|alias`) -> file.
    public var links: [String: PreviewLinkTarget]
    /// For every embedded note (by its path) its own link map: targets resolve relative to the note they are
    /// written in.
    public var noteLinks: [String: [String: PreviewLinkTarget]]
    /// Text of the notes that are embedded (`![[Note]]`), by path.
    public var embeddedNotes: [String: String]
    /// Results of ```` ```tasks ```` blocks by the key of the block (`PreviewTaskView.key(forBlock:)`).
    public var taskViews: [String: PreviewTaskView]
    /// Results of ```` ```view ```` blocks (docs/18) by the key of the block, the same as for `taskViews`.
    public var viewBlocks: [String: PreviewViewBlock]
    /// What the `!include` lines of PlantUML diagrams stand for (``PlantUMLIncludeResolver``), by the path of the
    /// note or diagram file whose text holds the line (the same line means another file in another folder), then by
    /// the line without surrounding white space. `nil` until the host has looked: a diagram that includes something waits for it.
    public var diagramIncludes: [String: [String: PreviewDiagramInclude]]?
    /// Strings the page shows itself (callout titles, task states ...). Defaults to the localised ones.
    public var labels: [String: String]
    /// A single line break stays a soft break (a space), as CommonMark has it. Off by default: the page draws
    /// it as `<br>` like Obsidian (docs/02). The file never changes, only the drawing.
    public var strictLineBreaks: Bool

    public init(
        links: [String: PreviewLinkTarget] = [:],
        noteLinks: [String: [String: PreviewLinkTarget]] = [:],
        embeddedNotes: [String: String] = [:],
        taskViews: [String: PreviewTaskView] = [:],
        viewBlocks: [String: PreviewViewBlock] = [:],
        diagramIncludes: [String: [String: PreviewDiagramInclude]]? = nil,
        labels: [String: String] = PreviewLabels.localized(),
        strictLineBreaks: Bool = false
    ) {
        self.links = links
        self.noteLinks = noteLinks
        self.embeddedNotes = embeddedNotes
        self.taskViews = taskViews
        self.viewBlocks = viewBlocks
        self.diagramIncludes = diagramIncludes
        self.labels = labels
        self.strictLineBreaks = strictLineBreaks
    }

    /// The JSON the page reads (`environment` of `window.note62.update`).
    var json: [String: Any] {
        var object: [String: Any] = [
            "links": Self.json(ofLinks: links),
            "noteLinks": noteLinks.mapValues(Self.json(ofLinks:)),
            "notes": embeddedNotes,
            "taskViews": taskViews.mapValues(\.json),
            "viewBlocks": viewBlocks.mapValues(\.json),
            "labels": labels,
            "strictLineBreaks": strictLineBreaks,
        ]
        if let diagramIncludes { object["diagramIncludes"] = diagramIncludes.mapValues { $0.mapValues(\.json) } }
        return object
    }

    /// The names in NFC. The disk may spell a name decomposed: for Swift both forms are one key, for JavaScript they
    /// are two, so the page looks a target up in NFC (`lookupLink`). The paths keep the spelling of the disk.
    private static func json(ofLinks links: [String: PreviewLinkTarget]) -> [String: Any] {
        Dictionary(
            links.map { ($0.key.precomposedStringWithCanonicalMapping, $0.value.json) }, uniquingKeysWith: { a, _ in a }
        )
    }
}

/// Localised strings handed to the page (callout titles, task states, error headings). All user-facing text
/// goes through `Localizable.strings` (AGENTS.md).
public enum PreviewLabels {
    public static func localized() -> [String: String] {
        var labels: [String: String] = [:]
        for type in [
            "note", "info", "tip", "success", "question", "warning", "danger", "bug", "example", "quote", "you",
            "agent",
        ] {
            labels["callout.\(type)"] = string("callout.\(type)")
        }
        for state in ["open", "progress", "done", "cancelled", "postponed"] {
            labels["task.\(state)"] = string("task.\(state)")
        }
        // The page writes dates like the app does (the same ICU locale, region included).
        labels["locale"] = Locale.current.identifier(.bcp47)
        // The 12 or 24 hours the person has chosen (the page writes the times of tasks and events with it).
        // The plural forms are picked by the language of the templates (the localization of the bundle), which can
        // differ from the locale of dates above (an app in Czech on a system with another region or language).
        labels["pluralLocale"] = Bundle.module.preferredLocalizations.first ?? "en"
        labels["hourCycle"] = hourCycle(of: .current)
        labels["today"] = string("due.today")
        labels["tomorrow"] = string("due.tomorrow")
        labels["diagramError"] = string("diagram.error")
        labels["diagramZoom"] = string("diagram.zoom")
        labels["diagramZoomClose"] = string("diagram.zoom.close")
        labels["markmapEmpty"] = string("diagram.markmapEmpty")
        labels["properties"] = string("frontmatter.properties")
        labels["habitRecord"] = string("habit.record")
        labels["transclusionLimit"] = string("transclusion.limit")
        labels["tasksPlaceholder"] = string("tasks.placeholder")
        labels["tasksEmpty"] = string("tasks.empty")
        labels["tasksError"] = string("tasks.error")
        // The values of typed table columns are written by the page; these are the marks and notices around them.
        for name in [
            "unreadable.number", "unreadable.money", "unreadable.percent", "unreadable.date", "noticeExtra",
            "noticeLimit", "summary.sum", "summary.avg", "summary.count", "summary.min", "summary.max",
        ] {
            labels["table.\(name)"] = string("table.\(name)")
        }
        // The number of rows left out is written in the page, so every plural form goes there (CLDR categories).
        let viewNames = ["placeholder", "empty", "error", "open", "undated"]
        for name in viewNames + ["more.one", "more.few", "more.many", "more.other"] {
            labels["view.\(name)"] = string("view.\(name)")
        }
        return labels
    }

    /// The clock of the locale as the page names it (`Intl.DateTimeFormat`: `h11`, `h12`, `h23`, `h24`).
    static func hourCycle(of locale: Locale) -> String {
        switch locale.hourCycle {
        case .zeroToEleven: "h11"
        case .oneToTwelve: "h12"
        case .zeroToTwentyThree: "h23"
        case .oneToTwentyFour: "h24"
        @unknown default: "h23"
        }
    }

    private static func string(_ key: String) -> String {
        NSLocalizedString(key, bundle: .module, comment: "Text shown by the note preview")
    }
}
