import Foundation

/// Localised strings handed to the preview JS (callout titles, task states, error headings).
/// All user-facing text goes through Localizable.strings (AGENTS.md).
enum Labels {
    static func dictionary() -> [String: String] {
        var d: [String: String] = [:]
        for t in ["note", "info", "tip", "success", "question", "warning", "danger", "bug", "example", "quote"] {
            d["callout.\(t)"] = NSLocalizedString("callout.\(t)", comment: "Callout title when the note gives none")
        }
        for s in ["open", "progress", "done", "cancelled"] {
            d["task.\(s)"] = NSLocalizedString("task.\(s)", comment: "Accessibility label of the task circle")
        }
        d["diagramError"] = NSLocalizedString("diagram.error", comment: "Heading of the red block shown instead of a broken diagram")
        d["properties"] = NSLocalizedString("frontmatter.properties", comment: "Title of the collapsed frontmatter table")
        d["transclusionLimit"] = NSLocalizedString("transclusion.limit", comment: "Shown when an embedded note would recurse or is nested too deeply")
        d["tasksPlaceholder"] = NSLocalizedString("tasks.placeholder", comment: "Placeholder of a ```tasks block in the prototype")
        d["tasksEmpty"] = NSLocalizedString("tasks.empty", comment: "Empty task view")
        return d
    }
}
