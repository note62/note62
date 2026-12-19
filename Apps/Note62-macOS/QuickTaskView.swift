import EditorKit
import IconKit
import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// "Add Task…" from the menu of the icon (docs/07, "Rychlé zadání"): one line for the text and under it the chips of
/// the due date, priority, repeat and tags. A token typed into the line shows in its chip at once (the grammar is
/// `TasksKit`'s, see ``QuickTaskDraft``); a chip writes its token into the line. Return adds the task and closes the
/// window, ⌘Return adds it and keeps the window open with an empty field.
struct QuickTaskView: View {
    let model: CaptureDeskModel
    let chrome: ChromePalette
    var close: () -> Void
    /// Shows the note a task went to in the app (a window of its vault, which opens when there is none).
    var openNote: (String, VaultSession) -> Void = { _, _ in }
    @State private var text = ""
    @State private var failure: String?
    @State private var confirmation: String?
    @State private var isSaving = false
    @State private var confirmationTimer: Task<Void, Never>?
    @State private var showsDue = false
    @State private var showsTags = false
    @AppStorage(QuickTaskTarget.storageKey) private var targetName = QuickTaskTarget.today.rawValue
    @State private var knownTags: [String] = []
    @FocusState private var focused: Bool
    @Environment(\.locale) private var locale

    private var draft: QuickTaskDraft { QuickTaskDraft(text: text) }
    private var today: TaskDate { TaskDates.day(Date()) ?? TaskDate(year: 2000, month: 1, day: 1)! }
    /// Tags of the vault that complete the `#word` at the end of the line.
    private var tagSuggestions: [String] { TagCompletion.suggestions(for: text, known: knownTags) }
    private var target: QuickTaskTarget { QuickTaskTarget(rawValue: targetName) ?? .today }

    var body: some View {
        let draft = draft
        VStack(alignment: .leading, spacing: 10) {
            TextField("Task", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { Task { await add(.addAndClose) } }
                .accessibilityLabel(Text("Task"))
                .onKeyPress(.tab) {
                    // Tab takes the first suggested tag, else it moves on as usual.
                    guard let first = tagSuggestions.first else { return .ignored }
                    text = TagCompletion.completing(text, with: first)
                    return .handled
                }
            HStack(spacing: 6) {
                dueChip(draft)
                priorityChip(draft)
                recurrenceChip(draft)
                tagsChip(draft)
                Spacer(minLength: 4)
                targetChip
            }
            // The row of suggested tags takes the place of the hint, so the window keeps its height.
            Group {
                if failure == nil, confirmation == nil, !tagSuggestions.isEmpty { tagSuggestionRow } else { hint }
            }
            .frame(height: 24, alignment: .leading)
            // ⌘Return has no field of its own: a hidden button owns the shortcut.
            Button("") { Task { await add(.addAndKeepOpen) } }
                .keyboardShortcut(.return, modifiers: .command)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .padding(14)
        .onAppear { focused = true }
        // Again when the vault becomes available (the window can open while the vault is still being restored).
        .task(id: model.tagsSource) { knownTags = await model.knownTags() }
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
                        chip(.tag, name, active: false)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private var hint: some View {
        if let failure {
            Text(failure).chromeFont(11.5).foregroundStyle(chrome.dangerText)
        } else if let confirmation {
            Text(confirmation).chromeFont(11.5).foregroundStyle(chrome.accentText)
        } else {
            Text("Return adds the task, ⌘Return adds it and keeps the window open.")
                .chromeFont(11.5).foregroundStyle(chrome.muted)
        }
    }

    // MARK: Chips

    private func chip(_ icon: AppIcon, _ title: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            AppIconView(icon, size: 12)
            Text(verbatim: title).lineLimit(1)
        }
        .chromeFont(11.5)
        .foregroundStyle(active ? chrome.accentText : chrome.muted)
        .padding(.horizontal, 8).frame(height: 24)
        .background(chrome.control, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(active ? chrome.accent : chrome.border, lineWidth: 1))
        .contentShape(Rectangle())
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
                shown.map { QuickTaskFormat.dueLabel($0, locale: locale) } ?? String(localized: "Due Date"),
                active: shown != nil)
        }
        .buttonStyle(.plain)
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
            chip(.priority, draft.priority?.token ?? String(localized: "Priority"), active: draft.priority != nil)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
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
            chip(
                .recurrence, draft.recurrence.map { RecurrenceLabel.text(for: $0) } ?? String(localized: "Repeat"),
                active: draft.recurrence != nil)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
    }

    private func tagsChip(_ draft: QuickTaskDraft) -> some View {
        Button {
            showsTags = true
        } label: {
            chip(
                .tag,
                draft.tags.isEmpty ? String(localized: "Tags") : draft.tags.map { "#" + $0 }.joined(separator: " "),
                active: !draft.tags.isEmpty)
        }
        .buttonStyle(.plain)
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
            chip(Self.icon(target), Self.title(target), active: false)
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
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
        guard !isSaving, let line = draft.resolvingNaturalDue(today: today, locale: locale).line else { return }
        isSaving = true
        failure = nil
        let sent = text
        let session = model.writingSession
        let result = await model.addTask(line, to: target)
        // Only the write is guarded: the confirmation below runs on its own timer.
        isSaving = false
        switch result {
        case .success(let path):
            // Typing continues while the note is written: only what was sent leaves the field.
            let left = QuickCapture.draft(after: sent, current: text)
            text = left.text
            confirmation = String(localized: "Added to \(QuickTaskFormat.noteName(path))")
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
                    Button {
                        change(tag, false)
                    } label: {
                        AppIconView(.close, size: 12).foregroundStyle(chrome.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Remove Tag"))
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
