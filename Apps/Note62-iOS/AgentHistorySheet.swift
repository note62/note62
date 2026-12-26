import SharedUI
import SwiftUI

// The history of the conversations of the agent on the phone and the tablet (docs/09, "Historie konverzací"): the
// saved conversations of the vault to open, delete or clear, and a new conversation. The model is the one of the Mac
// (`AgentPanelModel`); this file only draws it.

struct AgentHistorySheet: View {
    let model: AgentPanelModel
    /// Closes the sheet (a conversation was opened or a new one started).
    let onClose: () -> Void
    @Environment(\.themePalette) private var palette
    @State private var confirmsClearing = false
    @State private var problem: Problem?

    private enum Problem {
        case needsUnlock
        case unavailable
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Conversation History")
                .font(.headline)
                .foregroundStyle(palette.text)
                .accessibilityAddTraits(.isHeader)
            content
            if model.historyRemovals > 0 { removals }
            if let problem {
                Text(message(problem)).font(.callout).foregroundStyle(palette.muted)
            }
            HStack(spacing: 8) {
                ActionButton(title: "Delete All") { confirmsClearing = true }
                    .disabled(!model.canDeleteHistory)
                ActionButton(title: "New Conversation") {
                    model.newConversation()
                    onClose()
                }
                Spacer()
                ActionButton(title: "Done", kind: .primary, action: onClose)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.background)
        .presentationDetents([.medium, .large])
        .flatSheet()
        .task { await model.refreshHistory() }
        .confirmationDialog(
            "Delete all saved conversations?", isPresented: $confirmsClearing, titleVisibility: .visible
        ) {
            Button("Delete All", role: .destructive) { model.deleteAllConversations() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They cannot be restored.")
        }
    }

    @ViewBuilder private var content: some View {
        if model.historyItems.isEmpty {
            Text("No saved conversations.")
                .font(.callout).foregroundStyle(palette.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(model.historyItems) { item in
                    row(item)
                        .listRowBackground(palette.background)
                        .swipeActions(edge: .trailing) {
                            Button("Delete Conversation", role: .destructive) { model.deleteConversation(item.id) }
                        }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func row(_ item: AgentHistoryItem) -> some View {
        HStack(spacing: 8) {
            Button {
                switch model.openConversation(item.id) {
                case .opened: onClose()
                case .needsUnlock: problem = .needsUnlock
                case .unavailable: problem = .unavailable
                }
            } label: {
                HStack(spacing: 8) {
                    if case .locked = item.content {
                        AppIconView(.lock, size: 14.5).foregroundStyle(palette.muted)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(item)).font(.body).foregroundStyle(palette.text).lineLimitForTextSize()
                        Text(caption(item)).font(.caption).foregroundStyle(palette.muted).lineLimitForTextSize()
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isDimmed(item) ? 0.55 : 1)
            .accessibilityLabel(Text("\(title(item)), \(caption(item))"))
            Button {
                model.deleteConversation(item.id)
            } label: {
                AppIconView(.trash).foregroundStyle(palette.muted).frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Delete the conversation “\(title(item))”"))
        }
    }

    /// Said until the person has seen that conversations were removed (they could not be encrypted, docs/16).
    private var removals: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(removalsMessage)
                .font(.callout).foregroundStyle(palette.dangerText)
                .frame(maxWidth: .infinity, alignment: .leading)
            ActionButton(title: "OK") { model.acknowledgeHistoryRemovals() }
        }
        .accessibilityElement(children: .combine)
    }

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
