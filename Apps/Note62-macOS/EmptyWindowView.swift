import SharedUI
import SwiftUI

/// The middle of a window without a tab (docs/09): the surface in the color of the frame and a muted hint with the
/// ways to start. Nothing opens by itself; the rows can be clicked, their shortcuts are those of the menu.
struct EmptyWindowView: View {
    let session: VaultSession
    @Binding var overlay: WindowOverlay?
    @Environment(\.chrome) private var chrome
    @Environment(\.newItemBinding) private var newItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            row("New Note", shortcut: "⌘N") {
                newItem?.wrappedValue = session.newItemModel(.note)
            }
            row("Quick Open…", shortcut: "⌘O") { overlay = .quickOpen }
            if session.dailyNoteCommands.contains(.today) {
                row("Today’s Daily Note", shortcut: "⌘D") {
                    Task { await DailyNoteCommand.today.performAndReveal(in: session) }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(chrome.chrome)
    }

    private func row(_ title: LocalizedStringKey, shortcut: String, action: @escaping () -> Void) -> some View {
        EmptyWindowRow(title: title, shortcut: shortcut, action: action)
    }
}

private struct EmptyWindowRow: View {
    let title: LocalizedStringKey
    let shortcut: String
    let action: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Text(title).frame(width: 170, alignment: .trailing)
                Text(verbatim: shortcut).foregroundStyle(chrome.faint).frame(width: 40, alignment: .leading)
            }
            .chromeFont(13)
            .foregroundStyle(hovering ? chrome.text : chrome.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
