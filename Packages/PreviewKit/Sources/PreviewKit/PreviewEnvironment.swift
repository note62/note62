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
    /// `open`, `progress`, `done` or `cancelled`.
    public var state: String
    public var text: String

    public init(state: String, text: String) {
        self.state = state
        self.text = text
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
    /// Results of ```` ```tasks ```` blocks by view name.
    public var taskViews: [String: [PreviewTaskItem]]
    /// Strings the page shows itself (callout titles, task states ...). Defaults to the localised ones.
    public var labels: [String: String]

    public init(
        links: [String: PreviewLinkTarget] = [:],
        noteLinks: [String: [String: PreviewLinkTarget]] = [:],
        embeddedNotes: [String: String] = [:],
        taskViews: [String: [PreviewTaskItem]] = [:],
        labels: [String: String] = PreviewLabels.localized()
    ) {
        self.links = links
        self.noteLinks = noteLinks
        self.embeddedNotes = embeddedNotes
        self.taskViews = taskViews
        self.labels = labels
    }

    /// The JSON the page reads (`environment` of `window.note62.update`).
    var json: [String: Any] {
        [
            "links": links.mapValues(\.json),
            "noteLinks": noteLinks.mapValues { $0.mapValues(\.json) },
            "notes": embeddedNotes,
            "taskViews": taskViews.mapValues { $0.map { ["state": $0.state, "text": $0.text] } },
            "labels": labels,
        ]
    }
}

/// Localised strings handed to the page (callout titles, task states, error headings). All user-facing text
/// goes through `Localizable.strings` (AGENTS.md).
public enum PreviewLabels {
    public static func localized() -> [String: String] {
        var labels: [String: String] = [:]
        for type in ["note", "info", "tip", "success", "question", "warning", "danger", "bug", "example", "quote"] {
            labels["callout.\(type)"] = string("callout.\(type)")
        }
        for state in ["open", "progress", "done", "cancelled"] {
            labels["task.\(state)"] = string("task.\(state)")
        }
        labels["diagramError"] = string("diagram.error")
        labels["properties"] = string("frontmatter.properties")
        labels["transclusionLimit"] = string("transclusion.limit")
        labels["tasksPlaceholder"] = string("tasks.placeholder")
        labels["tasksEmpty"] = string("tasks.empty")
        return labels
    }

    private static func string(_ key: String) -> String {
        NSLocalizedString(key, bundle: .module, comment: "Text shown by the note preview")
    }
}
