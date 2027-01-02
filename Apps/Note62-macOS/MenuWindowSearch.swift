import AppKit
import IconKit
import IconKitUI
import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// The search of the window under the icon and the place of its results (docs/09, "Ikona v menubaru"): while
/// something is typed, the results stand in place of `content`. `content` only shrinks to nothing meanwhile, it is
/// not removed, so what is typed in it stays. The rules are in `MenuWindowSearchModel`.
struct MenuWindowSearchArea<Content: View>: View {
    let state: MenuWindowState
    /// The note of the window: it takes the keyboard when it appears.
    let desk: CaptureDeskModel
    /// Opens the note at this path in the main window.
    let open: (String) -> Void
    /// Opens a link in the text of a task.
    let openLink: (TaskTextPart, TaskViewRow) -> Void
    let close: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.chrome) private var chrome
    @Environment(\.menuBox) private var box

    private var session: VaultSession? { state.session }
    private var layout: MenuWindow.Layout { state.layout }

    var body: some View {
        let search = layout.parts.contains(.search) ? state.search : nil
        let isSearching = search?.isSearching == true
        VStack(spacing: 0) {
            if let search { field(search) }
            VStack(spacing: 0) { content }
                .frame(height: isSearching ? 0 : nil, alignment: .top)
                .clipped()
                .opacity(isSearching ? 0 : 1)
                .allowsHitTesting(!isSearching)
                // Nor may a shortcut of something out of sight act (⌘Return of a new task).
                .disabled(isSearching)
                .accessibilityHidden(isSearching)
            if let search, isSearching {
                ThinDivider(color: chrome.menuWindowDivider)
                MenuWindowResults(model: search, open: open, openLink: openLink)
                    // The keyboard may be on a result; Esc empties the search from there too.
                    .onExitCommand { if !search.clear() { close() } }
            }
        }
        .task(id: session.map(ObjectIdentifier.init)) {
            // The search of another vault is left: it must not go on with a session that is gone.
            state.search?.query = ""
            state.search = session.map { MenuWindowSearchModel(session: $0) }
        }
        .onChange(of: session?.indexRevision) { state.search?.refresh() }
        .onChange(of: session?.indexState) { state.search?.refresh() }
        // Meanings of notes and the text of attachments arrive without a change of the index.
        .onChange(of: session?.searchRevision) { state.search?.refresh() }
    }

    private var noteIsShown: Bool {
        if case .ready = desk.state { true } else { false }
    }

    private func field(_ search: MenuWindowSearchModel) -> some View {
        HStack(spacing: 8) {
            AppIconView(.search, size: 14).foregroundStyle(box.muted).accessibilityHidden(true)
            MenuSearchField(
                text: Binding(get: { search.query }, set: { search.query = $0 }),
                takesKeyboard: layout.focus == .search, focus: layout.focus, focusRequest: state.searchFocusRequest,
                noteIsShown: noteIsShown, keepsKeyboard: search.keepsKeyboard(openedFor: layout.focus),
                color: NSColor(box.text),
                move: { search.moveSelection(by: $0) },
                submit: { if let hit = search.selected { open(hit.path) } },
                cancel: { if !search.clear() { close() } })
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(chrome.rect(8).fill(box.areaBackground))
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }
}

/// "Notes" and "Tasks" with what was found, or that nothing was.
private struct MenuWindowResults: View {
    let model: MenuWindowSearchModel
    let open: (String) -> Void
    let openLink: (TaskTextPart, TaskViewRow) -> Void
    @State private var contentHeight: CGFloat = 0
    @Environment(\.chrome) private var chrome

    private static let heights: ClosedRange<CGFloat> = 240...360

    var body: some View {
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if let failure = model.failure {
                        message(TaskEditFailureText.message(failure))
                    }
                    if model.foundNothing { message(String(localized: "Nothing found")) }
                    switch model.notes.phase {
                    case .unavailable: message(String(localized: "The search index is not available."))
                    case .failed(let text): message(String(localized: "The search failed: \(text)"))
                    case .idle, .searching, .results, .noResults: EmptyView()
                    }
                    if !model.notes.results.isEmpty {
                        heading("Notes")
                        ForEach(model.notes.results) { note in noteRow(note) }
                    }
                    if !model.tasks.isEmpty {
                        heading("Tasks")
                        ForEach(model.tasks) { row in taskRow(row) }
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { contentHeight = $0 }
            }
            .frame(height: min(max(contentHeight, Self.heights.lowerBound), Self.heights.upperBound))
            .onChange(of: model.selected?.id) { _, id in
                if let id { scroller.scrollTo(id) }
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(verbatim: text).chromeFont(13).foregroundStyle(chrome.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
    }

    private func heading(_ title: LocalizedStringKey) -> some View {
        Text(title).textCase(.uppercase).chromeFont(11.5, .semibold).foregroundStyle(chrome.menuWindowHeading)
            .accessibilityAddTraits(.isHeader)
            .padding(.top, 4)
    }

    private func noteRow(_ note: SearchResult) -> some View {
        let hit = MenuWindowHit.note(note)
        return Button {
            open(note.path)
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: note.title).chromeFont(13).foregroundStyle(chrome.text).lineLimit(1)
                Spacer(minLength: 8)
                Text(verbatim: note.folder).chromeFont(11.5).foregroundStyle(chrome.muted).lineLimit(1)
            }
            .frame(minHeight: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(MenuWindowSelection(isSelected: model.selected == hit))
        .id(hit.id)
    }

    private func taskRow(_ row: TaskViewRow) -> some View {
        let hit = MenuWindowHit.task(row)
        let parts = model.textParts(of: row)
        return HStack(spacing: 8) {
            TaskCircle(state: row.task.state, label: row.task.state == .inProgress ? "Task in progress" : "Task open") {
                model.toggle(row)
            }
            Button {
                open(row.notePath)
            } label: {
                HStack(spacing: 8) {
                    TaskLinkText(parts, linkColor: chrome.accentText, underlined: false)
                        .chromeFont(13).foregroundStyle(chrome.text).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(verbatim: row.noteName).chromeFont(11.5).foregroundStyle(chrome.muted).lineLimit(1)
                }
                .frame(minHeight: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .menuWindowTaskLinks(parts) { openLink($0, row) }
        }
        .modifier(MenuWindowSelection(isSelected: model.selected == hit))
        .id(hit.id)
    }
}

/// The background of the result that Return opens.
private struct MenuWindowSelection: ViewModifier {
    let isSelected: Bool
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8)
            .background(chrome.rect(6).fill(isSelected ? chrome.hover : .clear))
            .padding(.horizontal, -8)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The field of the search. AppKit, for the arrows, Return and Esc while the caret is in it, and because it must
/// not take the keyboard from the note just by being above it.
private struct MenuSearchField: NSViewRepresentable {
    @Binding var text: String
    /// The window was opened for a search.
    let takesKeyboard: Bool
    /// The part the caret was last asked into.
    let focus: MenuWindow.Focus?
    /// A new value moves the caret into the field.
    let focusRequest: Int
    let noteIsShown: Bool
    /// The field takes the keyboard back once the note is shown.
    let keepsKeyboard: Bool
    let color: NSColor
    let move: (Int) -> Void
    let submit: () -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MenuSearchTextField {
        let field = MenuSearchTextField()
        field.takesKeyboard = takesKeyboard
        field.noteIsShown = noteIsShown
        field.focusRequest = focusRequest
        field.focus = focus
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.placeholderString = String(localized: "Search notes and tasks…")
        field.setAccessibilityLabel(String(localized: "Search"))
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: MenuSearchTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.textColor = color
        // The caret was asked elsewhere: the field must not take it back.
        if focus != field.focus, focus != .search { field.leaveKeyboard() }
        field.focus = focus
        if noteIsShown, !field.noteIsShown, keepsKeyboard { field.takeKeyboard() }
        field.noteIsShown = noteIsShown
        if focusRequest != field.focusRequest { field.takeKeyboard() }
        field.focusRequest = focusRequest
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: MenuSearchField

        init(_ parent: MenuSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.move(-1)
            case #selector(NSResponder.moveDown(_:)): parent.move(1)
            case #selector(NSResponder.insertNewline(_:)): parent.submit()
            case #selector(NSResponder.cancelOperation(_:)): parent.cancel()
            // While the results are shown the note is out of sight: Tab must not take the typing there.
            case #selector(NSResponder.insertTab(_:)) where !parent.text.isEmpty: parent.move(1)
            case #selector(NSResponder.insertBacktab(_:)) where !parent.text.isEmpty: parent.move(-1)
            default: return false
            }
            return true
        }
    }
}

private final class MenuSearchTextField: NSTextField {
    var takesKeyboard = false
    var noteIsShown = false
    var focusRequest = 0
    var focus: MenuWindow.Focus?
    private let keyboard = KeyboardRequest()
    /// Off while the window chooses where the caret starts, so it is not here unless the window is for a search.
    private var isOpenForKeyboard = false

    override var acceptsFirstResponder: Bool { isOpenForKeyboard && super.acceptsFirstResponder }

    override func mouseDown(with event: NSEvent) {
        isOpenForKeyboard = true
        super.mouseDown(with: event)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        if takesKeyboard {
            takeKeyboard()
        } else {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                self?.isOpenForKeyboard = true
            }
        }
    }

    /// Takes the keyboard, and again for a moment: the window may not be key yet, and a note that appears asks for
    /// the keyboard a few times of its own.
    func takeKeyboard() {
        isOpenForKeyboard = true
        keyboard.take { [weak self] in
            guard let self, let window else { return false }
            if currentEditor() == nil { window.makeFirstResponder(self) }
            return true
        }
    }

    /// Stops taking the keyboard.
    func leaveKeyboard() {
        keyboard.cancel()
    }
}
