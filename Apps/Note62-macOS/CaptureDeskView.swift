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
            AppIconButton(.closeCircle, label: "Close", action: close)
            Spacer()
        }
        .padding(.horizontal, 8)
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
                ThinDivider(.vertical, palette: chrome).frame(height: 12)
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text(Self.relative(savedAt))
                }
            }
            Spacer()
            if CaptureDesk.canShare(note.text) {
                // `ShareLink` is no `Button`, so it gets the frame of `AppIconButton` by hand.
                ShareLink(item: note.text) {
                    AppIconView(.share, size: 15.5)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Share")
                .accessibilityLabel(Text("Share"))
            }
            AppIconButton(.openWindow, label: "Open in Note62", action: openInApp)
        }
        .chromeFont(12)
        .foregroundStyle(chrome.muted)
        .padding(.leading, 14).padding(.trailing, 8)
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
