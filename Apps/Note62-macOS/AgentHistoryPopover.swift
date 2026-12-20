import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// The history button of the panel header (docs/09): a list of the saved conversations to open, delete or clear.
/// The logic is in `AgentPanelModel`; this file only draws it.
struct AgentHistoryButton: View {
    let model: AgentPanelModel
    @Environment(\.chrome) private var chrome
    @State private var open = Self.opensAtStart

    var body: some View {
        AppIconButton(.historyRestore, label: "Conversation History") {
            Task { await model.refreshHistory() }
            open.toggle()
        }
        .popover(isPresented: $open, arrowEdge: .bottom) {
            AgentHistoryPopover(model: model) { open = false }.solidPopover()
        }
        .task { await model.refreshHistory() }
    }

    /// Debug builds: `-N62OpenHistoryPopover YES` opens the popover at once (for the screenshots).
    private static var opensAtStart: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "N62OpenHistoryPopover")
        #else
        false
        #endif
    }
}

private struct AgentHistoryPopover: View {
    let model: AgentPanelModel
    let close: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var confirmsClearing = false
    @State private var problem: Problem?
    /// The remembered size (#911, global); changes while the grip is dragged and is saved when the drag ends.
    @State private var size = AgentHistorySizeStore().load(windowSize: NSApp.mainWindow?.frame.size)
    @State private var dragStart: (mouse: CGPoint, size: CGSize)?

    private enum Problem {
        case needsUnlock
        case unavailable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("History").chromeFont(12, .semibold).foregroundStyle(chrome.text)
                Spacer()
                Button("Delete All") { confirmsClearing = true }
                    .buttonStyle(AppButtonStyle(.text, palette: chrome))
                    .disabled(!model.canDeleteHistory)
            }
            .padding(.horizontal, 12)
            .frame(height: 32)
            chrome.hairline.frame(height: 1)
            if model.historyItems.isEmpty {
                Text("No saved conversations.").chromeFont(11.5).foregroundStyle(chrome.muted)
                    .frame(maxWidth: .infinity).padding(.vertical, 22)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.historyItems) { item in row(item) }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: .infinity)
            }
            if model.historyRemovals > 0 {
                chrome.hairline.frame(height: 1)
                HStack(alignment: .top, spacing: 8) {
                    Text(removalsMessage)
                        .chromeFont(11).foregroundStyle(chrome.dangerText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("OK") { model.acknowledgeHistoryRemovals() }
                        .buttonStyle(AppButtonStyle(.secondary, palette: chrome))
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }
            if let problem {
                chrome.hairline.frame(height: 1)
                Text(message(problem)).chromeFont(11).foregroundStyle(chrome.muted)
                    .padding(.horizontal, 12).padding(.vertical, 8)
            }
            // A strip of its own for the grip, so it never covers the delete button of the last row.
            HStack {
                Spacer(minLength: 0)
                resizeGrip
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .confirmationDialog("Delete all saved conversations?", isPresented: $confirmsClearing) {
            Button("Delete All", role: .destructive) { model.deleteAllConversations() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They cannot be restored.")
        }
    }

    /// The grip in the bottom right corner, like the one of a resizable macOS panel. A popover cannot be resized by
    /// the system, so the drag is measured on the screen (the popover moves while it grows) and the size is limited
    /// by `AgentHistorySize`.
    private var resizeGrip: some View {
        AppIconView(.resizeCorner, size: 12)
            .foregroundStyle(chrome.faint)
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
            .help(Text("Resize the History"))
            .accessibilityLabel(Text("Resize the History"))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { _ in
                        let mouse = NSEvent.mouseLocation
                        let start = dragStart ?? (mouse, size)
                        dragStart = start
                        // Screen y grows upward, the size downward.
                        size = AgentHistorySize.resized(
                            from: start.size,
                            translation: CGSize(width: mouse.x - start.mouse.x, height: start.mouse.y - mouse.y),
                            windowSize: NSApp.mainWindow?.frame.size)
                    }
                    .onEnded { _ in
                        dragStart = nil
                        AgentHistorySizeStore().save(size)
                    }
            )
    }

    private func row(_ item: AgentHistoryItem) -> some View {
        HStack(spacing: 6) {
            Button {
                switch model.openConversation(item.id) {
                case .opened: close()
                case .needsUnlock: problem = .needsUnlock
                case .unavailable: problem = .unavailable
                }
            } label: {
                HStack(spacing: 8) {
                    if case .locked = item.content {
                        AppIconView(.lock, size: 11).foregroundStyle(chrome.faint)
                            .frame(width: 14).accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(item)).chromeFont(12).foregroundStyle(chrome.text).lineLimit(1)
                        Text(caption(item)).chromeFont(10.5).foregroundStyle(chrome.faint).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, 12)
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isDimmed(item) ? 0.55 : 1)
            .accessibilityLabel(Text("\(title(item)), \(caption(item))"))
            AppIconButton(.trash, label: "Delete the conversation “\(title(item))”") {
                model.deleteConversation(item.id)
            }
            .padding(.trailing, 8)
        }
    }

    /// Said until the person has seen that conversations were removed (they could not be encrypted, docs/16).
    private var removalsMessage: LocalizedStringKey {
        let count = model.historyRemovals
        return
            "\(count) saved conversations held a note that is protected now and could not be encrypted, so they were removed."
    }

    private func isDimmed(_ item: AgentHistoryItem) -> Bool {
        if case .locked = item.content { return !model.canOpenLockedConversations }
        return false
    }

    private func title(_ item: AgentHistoryItem) -> String {
        switch item.content {
        case .conversation(let title, _): title
        case .locked: String(localized: "Locked Conversation")
        }
    }

    private func caption(_ item: AgentHistoryItem) -> String {
        let date = item.date.formatted(date: .abbreviated, time: .shortened)
        if case .conversation(_, let agent) = item.content { return "\(agent) · \(date)" }
        return date
    }

    private func message(_ problem: Problem) -> String {
        switch problem {
        case .needsUnlock: String(localized: "Unlock the notes to open this conversation.")
        case .unavailable: String(localized: "This conversation can no longer be opened.")
        }
    }
}
