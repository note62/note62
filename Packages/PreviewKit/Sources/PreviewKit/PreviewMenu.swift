import Foundation

/// The state of a task as the page knows it (the class names of `docs/07`: `[ ]`, `[@]`, `[x]`, `[-]`, `[~]`).
public enum PreviewTaskState: String, Sendable, CaseIterable {
    case open
    case progress
    case done
    case cancelled
    case postponed
}

/// Which task a menu command is about.
public enum PreviewTaskTarget: Equatable, Sendable {
    /// A task of the shown note, on this 0-based line.
    case line(Int)
    /// A task of a ```` ```tasks ```` block: the note, the line and the text of the line as the view saw it.
    case viewTask(path: String, line: Int, source: String)
}

/// The priority of a task as the menu offers it (`!`, `!!`, `!!!`).
public enum PreviewTaskPriority: String, Sendable, CaseIterable {
    case none, low, medium, high
}

/// The repeat of a task as the menu offers it: the quick choices of the date picker (`RecurrenceQuickChoice`), and
/// `custom` ("Custom…"), which opens the recurrence editor (`PreviewControllerDelegate.preview(_:editRecurrenceOf:)`).
public enum PreviewTaskRecurrence: String, Sendable, CaseIterable {
    case none, daily, weekdays, weekly, monthly, yearly, custom
}

/// The due date of a task as the menu offers it: a quick choice, or no date.
public enum PreviewTaskDue: String, Sendable, CaseIterable {
    case today, tomorrow, nextWeek, none
}

/// A change of a task that the menu makes besides its state.
public enum PreviewTaskChange: Equatable, Sendable {
    case priority(PreviewTaskPriority)
    case recurrence(PreviewTaskRecurrence)
    case due(PreviewTaskDue)
}

/// What a task has now, so that the menu checks the current choices. The host reads it from the line of the task
/// (the page does not know the tokens of a line).
public struct PreviewTaskDetails: Equatable, Sendable {
    public var priority: PreviewTaskPriority
    /// The quick choice the task repeats by; `.none` for no repeat and for one written by hand (see
    /// `customRecurrence`).
    public var recurrence: PreviewTaskRecurrence
    /// The localized text of a repeat that is no quick choice (`Every 2 weeks`); the menu shows it as a checked
    /// entry, which opens the recurrence editor like "Custom…".
    public var customRecurrence: String?
    /// The quick choice the due date equals today (`.none`: no date); nil when the date is none of them.
    public var due: PreviewTaskDue?

    public init(
        priority: PreviewTaskPriority = .none, recurrence: PreviewTaskRecurrence = .none,
        customRecurrence: String? = nil, due: PreviewTaskDue? = PreviewTaskDue.none
    ) {
        self.priority = priority
        self.recurrence = recurrence
        self.customRecurrence = customRecurrence
        self.due = due
    }
}

/// A place in the source as the page knows it from the parser: the 0-based line and the column in it (UTF-16 units, the
/// prefixes of containers such as `> ` and `- ` counted).
public struct PreviewSourcePosition: Equatable, Sendable {
    public var line: Int
    public var column: Int

    public init(line: Int, column: Int) {
        self.line = line
        self.column = column
    }
}

/// The spot of a ⌥-click in the source: the line, and the word under the pointer with which of the equal words of the
/// line it is and how far into it the pointer is, so that the editor puts its cursor to the same place (the line only
/// when the pointer is between words). `source` is the very position the parser gave the text that was clicked, where the
/// page has one.
public struct PreviewEditPoint: Equatable, Sendable {
    public var line: Int
    public var word: String?
    public var occurrence: Int
    public var offset: Int
    public var source: PreviewSourcePosition?

    public init(
        line: Int, word: String? = nil, occurrence: Int = 0, offset: Int = 0, source: PreviewSourcePosition? = nil
    ) {
        self.line = line
        self.word = word
        self.occurrence = occurrence
        self.offset = offset
        self.source = source
    }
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
        /// What the task has now; set by the controller from the host (the page does not send it). Without it the
        /// menu offers the states only.
        public var details: PreviewTaskDetails?

        public init(state: PreviewTaskState, target: PreviewTaskTarget, details: PreviewTaskDetails? = nil) {
            self.state = state
            self.target = target
            self.details = details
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

/// Which property of a task a submenu changes.
public enum PreviewTaskSubmenu: String, Equatable, Sendable, CaseIterable {
    case priority, recurrence, due
}

/// One choice of a submenu: the change it makes, and whether it is the current value (shown with a check mark).
/// `customTitle` is the text of a repeat written by hand (its entry opens the recurrence editor).
public struct PreviewTaskChoice: Equatable, Sendable {
    public var change: PreviewTaskChange
    public var customTitle: String?
    public var isCurrent: Bool

    public init(_ change: PreviewTaskChange, isCurrent: Bool, customTitle: String? = nil) {
        self.change = change
        self.isCurrent = isCurrent
        self.customTitle = customTitle
    }
}

/// One entry of the context menu of the preview.
public enum PreviewMenuItem: Equatable, Sendable {
    /// Set the task to this state; `isCurrent` is its state now (shown with a check mark).
    case taskState(PreviewTaskState, isCurrent: Bool)
    /// A submenu of the task (priority, repeat, due date) with its choices.
    case taskSubmenu(PreviewTaskSubmenu, [PreviewTaskChoice])
    case openLink
    case copyLink
    case copyImage
    case copySelection
    /// The source lines of the selection (Markdown), not its text.
    case copyMarkdown
    case editNote
    /// The editor with the source of the selection selected.
    case editSelection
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
            if let details = task.details { groups.append(taskSubmenus(details)) }
        }
        if context.link != nil { groups.append([.openLink, .copyLink]) }
        var copies: [PreviewMenuItem] = []
        if context.image != nil { copies.append(.copyImage) }
        if context.hasSelection { copies += [.copySelection, .copyMarkdown] }
        if !copies.isEmpty { groups.append(copies) }
        groups.append([context.hasSelection ? .editSelection : .editNote])
        var items: [PreviewMenuItem] = []
        for group in groups {
            if !items.isEmpty { items.append(.separator) }
            items += group
        }
        return items
    }

    /// Priority, repeat and due date. The repeat: Don't Repeat, the quick choices, a repeat written by hand as one more
    /// checked entry, and "Custom…" (docs/07).
    private static func taskSubmenus(_ details: PreviewTaskDetails) -> [PreviewMenuItem] {
        let priorities = PreviewTaskPriority.allCases.map {
            PreviewTaskChoice(.priority($0), isCurrent: $0 == details.priority)
        }
        let custom = details.customRecurrence
        var recurrences = PreviewTaskRecurrence.allCases.filter { $0 != .custom }.map {
            PreviewTaskChoice(.recurrence($0), isCurrent: custom == nil && $0 == details.recurrence)
        }
        if let custom {
            recurrences.append(PreviewTaskChoice(.recurrence(.custom), isCurrent: true, customTitle: custom))
        }
        recurrences.append(PreviewTaskChoice(.recurrence(.custom), isCurrent: false))
        let dues = PreviewTaskDue.allCases.map { PreviewTaskChoice(.due($0), isCurrent: $0 == details.due) }
        return [.taskSubmenu(.priority, priorities), .taskSubmenu(.recurrence, recurrences), .taskSubmenu(.due, dues)]
    }

    /// Whether a separator follows the choice `change` in its submenu (`next` is the choice after it): after "None"
    /// of the priority, after "Don't Repeat", and before the entries that open the recurrence editor, as the date
    /// picker groups them.
    public static func endsGroup(_ change: PreviewTaskChange, before next: PreviewTaskChange?) -> Bool {
        switch change {
        case .priority(.none), .recurrence(.none): true
        case .recurrence(let value): value != .custom && next == .recurrence(.custom)
        default: false
        }
    }
}
