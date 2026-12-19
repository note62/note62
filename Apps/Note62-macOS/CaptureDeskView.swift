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
    var openTaskNote: (String, VaultSession) -> Void = { _, _ in }
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @AppStorage(EditorSetting.fontSizeKey) private var fontSize = TextSize.default

    private var active: ActiveTheme { appearance.active(colorScheme, contrast) }
    private var chrome: ChromePalette { ChromePalette(active) }

    var body: some View {
        VStack(spacing: 0) {
            if model.mode == .note { topBar }
            content
            if case .ready(let note) = model.state, model.mode == .note {
                StatusLine(
                    note: note, savedAt: model.savedAt, chrome: chrome, openInApp: openInApp)
            }
        }
        .frame(width: CaptureDesk.size(for: model.mode).width, height: CaptureDesk.size(for: model.mode).height)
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
            QuickTaskView(model: model, chrome: chrome, close: close, openNote: openTaskNote)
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
