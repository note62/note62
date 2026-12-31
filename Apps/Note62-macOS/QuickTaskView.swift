import EditorKit
import IconKit
import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// The field of a new task in the window under the icon (docs/07, "Rychlé zadání"): one line for the text and under it
/// the chips of the due date, priority, repeat and tags. A token typed into the line shows in its chip at once (the grammar is
/// `TasksKit`'s, see ``QuickTaskDraft``); a chip writes its token into the line. Return adds the task and empties
/// the field; with `closesOnReturn` (the window was opened by the shortcut of a new task) Return closes the window and
/// ⌘Return keeps it open.
struct QuickTaskView: View {
    let model: CaptureDeskModel
    /// The vault of the window: what is typed and not added is kept for it.
    let vaultID: UUID
    let chrome: ChromePalette
    var close: () -> Void
    /// Shows the note a task went to in the app (a window of its vault, which opens when there is none).
    var openNote: (String, VaultSession) -> Void = { _, _ in }
    var closesOnReturn = false
    /// A new value moves the caret into the field; `nil` leaves the caret where it is.
    var focusRequest: Int?
    /// The path of the note and the text of the line that was added.
    var onAdded: (String, String) -> Void = { _, _ in }
    @State private var failure: String?
    @State private var confirmation: String?
    @State private var confirmationTimer: Task<Void, Never>?
    @State private var showsDue = false
    @State private var showsTags = false
    @AppStorage(QuickTaskTarget.storageKey) private var targetName = QuickTaskTarget.today.rawValue
    @State private var knownTags: [String] = []
    @FocusState private var focused: Bool
    @Environment(\.locale) private var locale

    /// The line of the field. The desk keeps it, so it is there when the window opens again.
    private var text: String {
        get { model.taskDraft(for: vaultID) }
        nonmutating set { model.setTaskDraft(newValue, for: vaultID) }
    }
    private var draft: QuickTaskDraft { QuickTaskDraft(text: text) }
    private var today: TaskDate { TaskDates.day(Date()) ?? TaskDate(year: 2000, month: 1, day: 1)! }
    /// Tags of the vault that complete the `#word` at the end of the line.
    private var tagSuggestions: [String] { TagCompletion.suggestions(for: text, known: knownTags) }
    private var target: QuickTaskTarget { QuickTaskTarget(rawValue: targetName) ?? .today }

    var body: some View {
        let draft = draft
        VStack(alignment: .leading, spacing: 10) {
            // Where the task went shows in the emptied field, so the window keeps its height.
            TextField(
                text: Binding(get: { text }, set: { text = $0 }),
                prompt: Text(verbatim: confirmation == nil ? prompt : "")
            ) { Text("Task") }
            .textFieldStyle(.roundedBorder)
            .overlay(alignment: .leading) { confirmationLine }
            .focused($focused)
            // The request of the window may come before it is ready to take it (#1392).
            .background(TextFieldKeyboard(request: focusRequest))
            .onSubmit { Task { await add(closesOnReturn ? .addAndClose : .addAndKeepOpen) } }
            .accessibilityLabel(Text("Task"))
            .onKeyPress(.tab) {
                // Tab takes the first suggested tag, else it moves on as usual.
                guard let first = tagSuggestions.first else { return .ignored }
                text = TagCompletion.completing(text, with: first)
                return .handled
            }
            // The target goes under the chips when the row is too narrow for all of them (#1624).
            FlowRows(spacing: 6, isCentered: true, isLastAtEnd: true) {
                dueChip(draft)
                priorityChip(draft)
                recurrenceChip(draft)
                tagsChip(draft)
                targetChip
            }
            // Only what there is to say takes space under the chips.
            if let failure {
                Text(failure).chromeFont(11.5).foregroundStyle(chrome.dangerText)
            } else if !tagSuggestions.isEmpty {
                tagSuggestionRow.frame(height: 24, alignment: .leading)
            } else if closesOnReturn {
                Text("Return adds the task, ⌘Return adds it and keeps the window open.")
                    .chromeFont(11.5).foregroundStyle(chrome.muted)
            }
        }
        // ⌘Return has no field of its own: a hidden button owns the shortcut, outside of the stack and its spacing.
        .background {
            Button("") { Task { await add(.addAndKeepOpen) } }
                .keyboardShortcut(.return, modifiers: .command)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .padding(14)
        .onAppear { if focusRequest != nil { focused = true } }
        // A click into the field while the note loads: the note must not take the caret back.
        .onChange(of: focused) { _, isFocused in if isFocused { model.takesFocus = false } }
        .onChange(of: focusRequest) { _, request in if request != nil { focused = true } }
        // Esc clears what is typed first, then closes the window.
        .onExitCommand { if text.isEmpty { close() } else { text = "" } }
        // Again when the vault becomes available (the window can open while the vault is still being restored).
        .task(id: model.tagsSource) { knownTags = await model.knownTags() }
    }

    private var prompt: String {
        let shortcut = CaptureDesk.storedShortcut(for: .newTask)?.display(spaceName: String(localized: "Space"))
        return [String(localized: "New Task"), shortcut].compactMap(\.self).joined(separator: "  ")
    }

    /// The tags of the vault that start with what is typed after `#`: a click (or Tab, for the first) completes it.
    @ViewBuilder private var tagSuggestionRow: some View {
        let suggestions = tagSuggestions
        if !suggestions.isEmpty {
            HStack(spacing: 6) {
                ForEach(suggestions, id: \.self) { name in
                    Button {
                        text = TagCompletion.completing(text, with: name)
                        focused = true
                    } label: {
                        chip(.tag, name)
                    }
                    .buttonStyle(chipStyle(active: false))
                }
            }
        }
    }

    @ViewBuilder private var confirmationLine: some View {
        if let confirmation, text.isEmpty {
            Text(confirmation).chromeFont(11.5).foregroundStyle(chrome.accentText)
                .lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 8)
                .allowsHitTesting(false)
        }
    }

    // MARK: Chips

    /// The content of a chip: the icon and the text; the look (outline, accent when on) is `AppButtonStyle`.
    private func chip(_ icon: AppIcon, _ title: String) -> some View {
        HStack(spacing: 4) {
            AppIconView(icon, size: 12)
            Text(verbatim: title).lineLimit(1)
        }
    }

    private func chipStyle(active: Bool) -> AppButtonStyle {
        AppButtonStyle(active ? .selected : .secondary, palette: chrome)
    }

    private func dueChip(_ draft: QuickTaskDraft) -> some View {
        // A term typed in words (`zítra`, `in 3 days`) shows what was understood; it becomes `@date` on adding.
        let understood = draft.naturalDue(today: today, locale: locale)
        let shown = draft.due ?? understood.map { TaskDue(date: $0.date) }
        return Button {
            showsDue = true
        } label: {
            chip(
                .calendar,
                shown.map { QuickTaskFormat.dueLabel($0, locale: locale) } ?? String(localized: "Due Date"))
        }
        .buttonStyle(chipStyle(active: shown != nil))
        .help(understood == nil ? Text(verbatim: "") : Text("Understood from the text"))
        .popover(isPresented: $showsDue, arrowEdge: .bottom) {
            DuePopover(due: shown) { due in
                // The chip replaces the term in words as well (it is first read as the token it would become).
                change {
                    $0 = $0.resolvingNaturalDue(today: today, locale: locale)
                    $0.setDue(due)
                }
                showsDue = false
            }
            .solidPopover()
        }
    }

    private func priorityChip(_ draft: QuickTaskDraft) -> some View {
        Menu {
            Button("No Priority") { change { $0.setPriority(nil) } }
            Divider()
            ForEach(TaskPriority.allCases, id: \.self) { priority in
                Toggle(
                    priority.token,
                    isOn: Binding(
                        get: { self.draft.priority == priority }, set: { _ in change { $0.setPriority(priority) } }))
            }
        } label: {
            chip(.priority, draft.priority?.token ?? String(localized: "Priority"))
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(chipStyle(active: draft.priority != nil)).fixedSize()
    }

    private func recurrenceChip(_ draft: QuickTaskDraft) -> some View {
        Menu {
            Button("No Repeat") { change { $0.setRecurrence(nil) } }
            Divider()
            ForEach(TaskRecurrence.presets, id: \.self) { recurrence in
                Toggle(
                    RecurrenceLabel.text(for: recurrence),
                    isOn: Binding(
                        get: { self.draft.recurrence == recurrence },
                        set: { _ in change { $0.setRecurrence(recurrence) } }
                    ))
            }
            if let current = draft.recurrence, !current.isPreset {
                Toggle(RecurrenceLabel.text(for: current), isOn: .constant(true))
            }
        } label: {
            chip(.recurrence, draft.recurrence.map { RecurrenceLabel.text(for: $0) } ?? String(localized: "Repeat"))
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(chipStyle(active: draft.recurrence != nil)).fixedSize()
    }

    private func tagsChip(_ draft: QuickTaskDraft) -> some View {
        Button {
            showsTags = true
        } label: {
            chip(
                .tag,
                draft.tags.isEmpty ? String(localized: "Tags") : draft.tags.map { "#" + $0 }.joined(separator: " "))
        }
        .buttonStyle(chipStyle(active: !draft.tags.isEmpty))
        .popover(isPresented: $showsTags, arrowEdge: .bottom) {
            QuickTaskTagsPopover(tags: draft.tags) { name, adds in
                change { adds ? $0.addTag(name) : $0.removeTag(name) }
            }
            .solidPopover()
        }
    }

    private var targetChip: some View {
        Menu {
            ForEach(QuickTaskTarget.allCases, id: \.self) { option in
                Toggle(
                    Self.title(option),
                    isOn: Binding(get: { target == option }, set: { _ in targetName = option.rawValue })
                )
            }
        } label: {
            chip(Self.icon(target), Self.title(target))
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(chipStyle(active: false)).fixedSize()
        .help("Where the task goes")
    }

    private static func title(_ target: QuickTaskTarget) -> String {
        switch target {
        case .today: String(localized: "Today's Note")
        case .inbox: String(localized: "Inbox")
        case .lastNote: String(localized: "Last Note")
        }
    }

    private static func icon(_ target: QuickTaskTarget) -> AppIcon {
        switch target {
        case .today: .dailyNote
        case .inbox: .inbox
        case .lastNote: .note
        }
    }

    // MARK: Writing

    /// Where the task went; a task for another day than today names the date too.
    private static func confirmation(of path: String, due: TaskDue?, today: TaskDate, locale: Locale) -> String {
        let note = QuickTaskFormat.noteName(path)
        guard let due, due.date != today else { return String(localized: "Added to \(note)") }
        return String(localized: "Added to \(note), due \(QuickTaskFormat.dueLabel(due, locale: locale))")
    }

    /// A chip sets its token in the line; the field keeps the keyboard.
    private func change(_ edit: (inout QuickTaskDraft) -> Void) {
        var changed = draft
        edit(&changed)
        text = changed.text
        failure = nil
        focused = true
    }

    private func add(_ key: QuickTaskKey) async {
        // A term in words becomes the token `@YYYY-MM-DD` here, on adding (docs/07).
        guard let line = draft.resolvingNaturalDue(today: today, locale: locale).line else { return }
        failure = nil
        let sent = text
        let due = draft.resolvingNaturalDue(today: today, locale: locale).due
        let session = model.writingSession
        let result = await model.addTask(line, to: target)
        switch result {
        case .success(let path):
            // Typing continues while the note is written: only what was sent leaves the field.
            let left = QuickCapture.draft(after: sent, current: text)
            model.taskWasAdded(sent, for: vaultID)
            confirmation = Self.confirmation(of: path, due: due, today: today, locale: locale)
            onAdded(path, line)
            if key.opensNote, let session { openNote(path, session) }
            let closes = key.closesWindow && left.close
            // A newer add replaces the timer, so it can neither clear its confirmation nor close the window.
            confirmationTimer?.cancel()
            confirmationTimer = Task {
                // A moment to read where the task went (then the window closes unless something is typed).
                try? await Task.sleep(for: closes ? .milliseconds(700) : .seconds(2))
                guard !Task.isCancelled else { return }
                confirmation = nil
                if closes, text.isEmpty { close() }
            }
        case .failure(.empty): break  // Nothing typed: nothing written, the field stays.
        case .failure(.locked):
            failure = String(localized: "The note is protected, so nothing is written to it from here.")
        case .failure(.failed(let message)) where !message.isEmpty: failure = message
        case .failure: failure = String(localized: "The task could not be written to the vault.")
        }
    }
}

/// The tags of the line: each with a button to remove it, and a field that adds one.
private struct QuickTaskTagsPopover: View {
    let tags: [String]
    /// The name, and whether it is added (else removed).
    var change: (String, Bool) -> Void
    @State private var name = ""
    @FocusState private var focused: Bool
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(tags, id: \.self) { tag in
                HStack {
                    Text(verbatim: "#" + tag).chromeFont(12).foregroundStyle(chrome.text)
                    Spacer()
                    AppIconButton(.close, label: "Remove Tag", size: .small) { change(tag, false) }
                }
            }
            TextField("Add tag", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit {
                    change(name, true)
                    name = ""
                }
        }
        .padding(12)
        .frame(width: 200)
        .onAppear { focused = true }
    }
}
