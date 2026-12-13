import Foundation

/// The state of a task as the page knows it (the class names of `docs/07`: `[ ]`, `[@]`, `[x]`, `[-]`).
public enum PreviewTaskState: String, Sendable, CaseIterable {
    case open
    case progress
    case done
    case cancelled
}

/// Which task a menu command is about.
public enum PreviewTaskTarget: Equatable, Sendable {
    /// A task of the shown note, on this 0-based line.
    case line(Int)
    /// A task of a ```` ```tasks ```` block: the note, the line and the text of the line as the view saw it.
    case viewTask(path: String, line: Int, source: String)
}

/// A link under the pointer.
public enum PreviewMenuLink: Equatable, Sendable {
    /// A web or mail link.
    case web(URL)
    /// A link to a note or an attachment; `atLine` is set for the source link of a task in a ```` ```tasks ```` block.
    case note(path: String?, target: String, fragment: String, atLine: Int?)

    /// What "Copy Link" puts on the pasteboard: the address, or the wiki link of a note.
    public var copyText: String {
        switch self {
        case .web(let url): url.absoluteString
        case .note(_, let target, let fragment, _): "[[" + target + (fragment.isEmpty ? "" : "#" + fragment) + "]]"
        }
    }
}

/// What is under the pointer when the context menu opens, as the page described it and the bridge validated it.
public struct PreviewMenuContext: Equatable, Sendable {
    public struct Task: Equatable, Sendable {
        public var state: PreviewTaskState
        public var target: PreviewTaskTarget

        public init(state: PreviewTaskState, target: PreviewTaskTarget) {
            self.state = state
            self.target = target
        }
    }

    public var task: Task?
    public var link: PreviewMenuLink?
    /// The address of an image (`note62://vault/…`, `http(s)://…`).
    public var image: URL?
    public var hasSelection: Bool
    /// The 0-based source line of the block under the pointer, where "Edit Note" takes the editor.
    public var line: Int?

    public init(
        task: Task? = nil, link: PreviewMenuLink? = nil, image: URL? = nil, hasSelection: Bool = false,
        line: Int? = nil
    ) {
        self.task = task
        self.link = link
        self.image = image
        self.hasSelection = hasSelection
        self.line = line
    }
}

/// One entry of the context menu of the preview.
public enum PreviewMenuItem: Equatable, Sendable {
    /// Set the task to this state; `isCurrent` is its state now (shown with a check mark).
    case taskState(PreviewTaskState, isCurrent: Bool)
    case openLink
    case copyLink
    case copyImage
    case copySelection
    case editNote
    case separator
}

/// The items of the context menu for a spot of the page. A pure function of the context, so that what the menu
/// offers is tested without a window: the system items of the web view (Reload, Back, Inspect Element, …) are not
/// among them, and "Edit Note" is always there.
public enum PreviewMenu {
    public static func items(for context: PreviewMenuContext) -> [PreviewMenuItem] {
        var groups: [[PreviewMenuItem]] = []
        if let task = context.task {
            groups.append(PreviewTaskState.allCases.map { .taskState($0, isCurrent: $0 == task.state) })
        }
        if context.link != nil { groups.append([.openLink, .copyLink]) }
        var copies: [PreviewMenuItem] = []
        if context.image != nil { copies.append(.copyImage) }
        if context.hasSelection { copies.append(.copySelection) }
        if !copies.isEmpty { groups.append(copies) }
        groups.append([.editNote])
        var items: [PreviewMenuItem] = []
        for group in groups {
            if !items.isEmpty { items.append(.separator) }
            items += group
        }
        return items
    }
}
