import EditorKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// What the desk under the icon in the menu bar shows (docs/09, "Ikona v menubaru"): the editor of `Capture.md`, or
/// the field of a task. The rules (target, counts, locked notes) are in `CaptureDesk`; this only holds the state.
@MainActor @Observable
final class CaptureDeskModel {
    enum Mode: Equatable {
        case note
        case task
    }

    enum State {
        case loading
        case ready(OpenNote)
        case noVault
        case locked
        case failed(String)
    }

    private(set) var state = State.loading
    var mode = Mode.note
    /// When the note was last written by the desk (shown relatively in the status line).
    var savedAt: Date?
    private var session: VaultSession?
    /// The note whose last write failed when the desk closed.
    private var unsaved: OpenNote?
    /// The vault `unsaved` belongs to: the same path in another vault is another note.
    private var unsavedVault: UUID?

    /// Opens the note of `session`. A repeated call replaces the editor (after the vault was changed).
    func load(from session: VaultSession?) async {
        close()
        guard let session else {
            state = .noVault
            return
        }
        self.session = session
        state = .loading
        do {
            let note: OpenNote
            // A text that could not be written when the desk closed is kept and shown again, never dropped.
            if let kept = unsaved, unsavedVault == session.vault.id, kept.path == session.captureDeskPath {
                kept.flushNow()
                if kept.isDirty {
                    note = kept
                } else {
                    unsaved = nil
                    note = try await session.openCaptureDeskNote()
                }
            } else {
                unsaved = nil
                note = try await session.openCaptureDeskNote()
            }
            state = .ready(note)
            // The cursor goes to the end of the text (after a final line break: on the empty line), and the editor
            // gets the keyboard.
            let lines = note.text.split(separator: "\n", omittingEmptySubsequences: false)
            let last = max(lines.count - 1, 0)
            note.editor.place(
                line: last, word: nil, source: (line: last, column: lines.last?.utf16.count ?? 0))
        } catch QuickCaptureError.locked {
            state = .locked
        } catch QuickCaptureError.failed(let message) where !message.isEmpty {
            state = .failed(message)
        } catch {
            state = .failed(String(localized: "The note could not be read."))
        }
    }

    /// Writes what is typed and lets the editor go (the popover closes, the vault changes).
    func close() {
        // `close()` is `false` when the text could not be written: the model keeps the note for the next opening.
        if case .ready(let note) = state, !note.close() {
            unsaved = note
            unsavedVault = session?.vault.id
        }
        state = .loading
    }

    /// The app quits: what is typed is written now, on this thread (the popover does not close first).
    func flushForQuit() {
        if case .ready(let note) = state { note.flushNow() }
        unsaved?.flushNow()
    }

    /// Adds a task to today's note; returns the message of a failure, `nil` when it was written.
    func addTask(_ text: String) async -> String? {
        guard let session else { return String(localized: "The task could not be written to the vault.") }
        do {
            try await session.captureTaskToToday(text)
            return nil
        } catch QuickCaptureError.empty {
            return ""
        } catch QuickCaptureError.locked {
            return String(localized: "The note is protected, so nothing is written to it from here.")
        } catch QuickCaptureError.failed(let message) where !message.isEmpty {
            return message
        } catch {
            return String(localized: "The task could not be written to the vault.")
        }
    }
}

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

    private var active: ActiveTheme { appearance.active(colorScheme, contrast) }
    private var chrome: ChromePalette { ChromePalette(active) }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            content
            if case .ready(let note) = model.state, model.mode == .note {
                StatusLine(note: note, savedAt: model.savedAt, chrome: chrome, openInApp: openInApp)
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
                message(text)
            }
        }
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
        } else if let result, !result.isEmpty {
            failure = result
        }
    }
}
