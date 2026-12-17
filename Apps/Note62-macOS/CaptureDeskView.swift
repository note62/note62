import EditorKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The window under the icon: the status line has the counts and the time of the last save; the colors, the text and
/// the highlighting come from the theme like in the main editor.
struct CaptureDeskView: View {
    let model: CaptureDeskModel
    var openInApp: () -> Void
    var close: () -> Void
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(EditorSetting.fontSizeKey) private var fontSize = TextSize.default
    /// Why moving the selection failed; shown above the status line.
    @State private var failure: String?

    private var active: ActiveTheme { appearance.active(colorScheme, contrast) }
    private var chrome: ChromePalette { ChromePalette(active) }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            content
            if let failure {
                Text(failure).chromeFont(11.5).foregroundStyle(chrome.dangerText).padding(.vertical, 4)
                    .frame(maxWidth: .infinity).background(chrome.chrome)
            }
            if case .ready(let note) = model.state, model.mode == .note {
                StatusLine(
                    note: note, savedAt: model.savedAt, chrome: chrome, openInApp: openInApp,
                    moveSelection: { Task { await moveSelection() } }, isMoving: model.isMoving)
            }
        }
        .frame(width: 500, height: 400)
        .background(chrome.background)
        .environment(\.chrome, chrome)
        .preferredColorScheme(appearance.preferredColorScheme)
        .tint(chrome.accent)
        .onExitCommand(perform: close)
    }

    private var topBar: some View {
        HStack {
            Button(action: close) {
                AppIconView(.closeCircle, size: 16).foregroundStyle(chrome.muted)
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel(Text("Close"))
            Spacer()
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(chrome.chrome)
    }

    @ViewBuilder private var content: some View {
        if model.mode == .task {
            TaskField(model: model, chrome: chrome, close: close)
        } else {
            switch model.state {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready(let note):
                EditorView(
                    session: note.editor,
                    configuration: EditorConfiguration(
                        theme: active.theme, fontSize: CGFloat(TextSize.clamped(fontSize)) + 2, lineWidth: nil,
                        accent: active.accent, horizontalMargin: 24, verticalMargin: 20)
                )
                .onChange(of: note.status) { _, status in
                    if status == .saved { model.savedAt = Date() }
                }
                // Same choice as in the main editor: saving is paused until the user settles the conflict.
                .alert(
                    "The note changed on disk",
                    isPresented: Binding(get: { note.conflict != nil }, set: { _ in })
                ) {
                    Button("Keep My Version", role: .cancel) { note.resolveConflict(.keepLocal) }
                    Button("Load from Disk", role: .destructive) { note.resolveConflict(.useDisk) }
                } message: {
                    Text("The file was changed by another app while you had unsaved changes here.")
                }
            case .noVault:
                message(String(localized: "Open a vault in Note62 first."))
            case .locked:
                message(String(localized: "The note is protected, so nothing is written to it from here."))
            case .failed(let text):
                message(text.isEmpty ? String(localized: "The note could not be read.") : text)
            }
        }
    }

    /// Moves the selected text into a new note in the Inbox; a failure is told, the text stays where it is.
    private func moveSelection() async {
        failure = nil
        guard await model.moveSelectionToNewNote(fallbackTitle: String(localized: "Untitled")) == nil,
            case .ready(let note) = model.state, note.editor.selectedText() != nil
        else { return }
        failure = String(localized: "The selection could not be moved to a new note.")
    }

    private func message(_ text: String) -> some View {
        Text(text).chromeFont(13).foregroundStyle(chrome.muted).multilineTextAlignment(.center).padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Counts, time of the last save, and the way to the main window.
private struct StatusLine: View {
    let note: OpenNote
    let savedAt: Date?
    let chrome: ChromePalette
    var openInApp: () -> Void
    var moveSelection: () -> Void
    var isMoving: Bool

    var body: some View {
        let stats = CaptureDesk.stats(of: note.text)
        HStack(spacing: 10) {
            Text(
                verbatim: [
                    String(localized: "\(stats.lines) lines"), String(localized: "\(stats.words) words"),
                    String(localized: "\(stats.characters) characters"),
                ].joined(separator: " · "))
            if let savedAt {
                Divider().frame(height: 12)
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text(Self.relative(savedAt))
                }
            }
            Spacer()
            Button(action: moveSelection) {
                AppIconView(.moveNote, size: 15)
            }
            .buttonStyle(.plain)
            .disabled(isMoving)
            .help("Move Selection to New Note")
            .accessibilityLabel(Text("Move Selection to New Note"))
            if CaptureDesk.canShare(note.text) {
                ShareLink(item: note.text) {
                    AppIconView(.share, size: 15)
                }
                .buttonStyle(.plain)
                .help("Share")
                .accessibilityLabel(Text("Share"))
            }
            Button(action: openInApp) {
                AppIconView(.openWindow, size: 15)
            }
            .buttonStyle(.plain)
            .help("Open in Note62")
            .accessibilityLabel(Text("Open in Note62"))
        }
        .chromeFont(12)
        .foregroundStyle(chrome.muted)
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(chrome.chrome)
    }

    static func relative(_ date: Date) -> String {
        if Date().timeIntervalSince(date) < 10 { return String(localized: "Just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

/// "Add Task…" from the menu: one line, Return writes it to today's note.
private struct TaskField: View {
    let model: CaptureDeskModel
    let chrome: ChromePalette
    var close: () -> Void
    @State private var text = ""
    @State private var failure: String?
    @State private var isSaving = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Task", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { Task { await save() } }
                .accessibilityLabel(Text("Task"))
            if let failure {
                Text(failure).chromeFont(11.5).foregroundStyle(chrome.dangerText)
            } else {
                Text("Return adds the task to today's note.").chromeFont(11.5).foregroundStyle(chrome.muted)
            }
            Spacer()
        }
        .padding(20)
        .onAppear { focused = true }
    }

    private func save() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        let sent = text
        let result = await model.addTask(sent)
        if result == nil {
            // Typing continues while the note is written: only what was sent leaves the field.
            let left = QuickCapture.draft(after: sent, current: text)
            text = left.text
            if left.close { close() }
        } else if let result {
            switch result {
            case .empty: break  // Nothing typed: nothing written, the field stays.
            case .locked: failure = String(localized: "The note is protected, so nothing is written to it from here.")
            case .failed(let message) where !message.isEmpty: failure = message
            case .failed: failure = String(localized: "The task could not be written to the vault.")
            }
        }
    }
}
