import SharedUI
import SwiftUI

// The cards of a conversation with an ACP agent (docs/08, docs/09): the plan, the tool calls, the permission
// questions and the files the agent changed with its own tools. The logic is in `AgentPanelModel`.

/// A card with the border and the background of the proposal cards.
private struct CardBackground: ViewModifier {
    @Environment(\.chrome) private var chrome

    func body(content: Content) -> some View {
        content
            .background(chrome.background)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(chrome.border))
    }
}

private extension AgentToolCard.Kind {
    var symbol: String {
        switch self {
        case .read: "doc.text"
        case .edit: "pencil"
        case .delete: "trash"
        case .move: "arrow.right.doc.on.clipboard"
        case .search: "magnifyingglass"
        case .execute: "terminal"
        case .think: "brain"
        case .fetch: "globe"
        case .other: "wrench.and.screwdriver"
        }
    }

    var label: String {
        switch self {
        case .read: String(localized: "Read")
        case .edit: String(localized: "Edit")
        case .delete: String(localized: "Delete")
        case .move: String(localized: "Move")
        case .search: String(localized: "Search")
        case .execute: String(localized: "Run")
        case .think: String(localized: "Think")
        case .fetch: String(localized: "Fetch")
        case .other: String(localized: "Tool")
        }
    }
}

// MARK: - Plan

struct AgentPlanCard: View {
    let items: [AgentPlanItem]
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Plan").chromeFont(12, .semibold).foregroundStyle(chrome.muted)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: symbol(item.status))
                        .font(.system(size: 11))
                        .foregroundStyle(item.status == .completed ? chrome.addedText : chrome.accent)
                        .accessibilityHidden(true)
                    Text(item.content).chromeFont(12.5)
                        .foregroundStyle(item.status == .completed ? chrome.muted : chrome.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(Text(spoken(item.status)))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardBackground())
    }

    private func symbol(_ status: AgentPlanItem.Status) -> String {
        switch status {
        case .completed: "checkmark.circle.fill"
        case .inProgress: "circle.lefthalf.filled"
        case .pending: "circle"
        }
    }

    private func spoken(_ status: AgentPlanItem.Status) -> String {
        switch status {
        case .completed: String(localized: "Done")
        case .inProgress: String(localized: "In progress")
        case .pending: String(localized: "Waiting")
        }
    }
}

// MARK: - Tool calls

struct AgentToolCallCard: View {
    let card: AgentToolCard
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: card.kind.symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(chrome.muted)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                // The agent's own words, shown as written.
                Text(card.title.isEmpty ? card.kind.label : card.title)
                    .chromeFont(12.5, .medium).foregroundStyle(chrome.text).lineLimit(2)
                if let detail = card.detail {
                    Text(detail).chromeFont(11.5).foregroundStyle(chrome.muted).lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            status
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .modifier(CardBackground())
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(spoken))
    }

    @ViewBuilder private var status: some View {
        switch card.status {
        case .pending, .running:
            ProgressView().controlSize(.mini).accessibilityHidden(true)
        case .completed:
            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                .foregroundStyle(chrome.addedText).accessibilityHidden(true)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                .foregroundStyle(chrome.danger).accessibilityHidden(true)
        }
    }

    private var spoken: String {
        switch card.status {
        case .pending: String(localized: "Waiting")
        case .running: String(localized: "In progress")
        case .completed: String(localized: "Done")
        case .failed: String(localized: "Failed")
        }
    }
}

// MARK: - Permission

struct AgentPermissionCardView: View {
    let card: AgentPermissionCard
    let model: AgentPanelModel
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "hand.raised.fill").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(chrome.accent).accessibilityHidden(true)
                Text("The agent asks for permission").chromeFont(12.5, .semibold).foregroundStyle(chrome.text)
            }
            if !card.title.isEmpty {
                Text(card.title).chromeFont(12.5).foregroundStyle(chrome.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            switch card.state {
            case .pending:
                VStack(spacing: 6) {
                    ForEach(card.options) { option in
                        Button {
                            model.answerPermission(card.id, option: option.id)
                        } label: {
                            Text(option.name).chromeFont(12.5, .semibold).frame(maxWidth: .infinity, minHeight: 30)
                        }
                        .buttonStyle(AgentChoiceButtonStyle(prominent: option.allows))
                    }
                }
            case .chosen(let id):
                let option = card.options.first { $0.id == id }
                Label(
                    String(localized: "Your answer: \(option?.name ?? id)"),
                    systemImage: option?.allows == true ? "checkmark.circle.fill" : "xmark.circle"
                )
                .chromeFont(12.5, .medium)
                .foregroundStyle(option?.allows == true ? chrome.addedText : chrome.muted)
            case .cancelled:
                Label("Not answered", systemImage: "minus.circle").chromeFont(12.5, .medium)
                    .foregroundStyle(chrome.muted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardBackground())
        .accessibilityElement(children: .contain)
    }
}

private struct AgentChoiceButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.chrome) private var chrome
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? Color.white : chrome.text)
            .background(prominent ? chrome.accent : chrome.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if !prominent { RoundedRectangle(cornerRadius: 8).strokeBorder(chrome.border) }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Changes outside ACP

/// Files the agent changed with its own tools, outside ACP: Note62 did not see them as proposals, so the panel
/// lists them (docs/08, "Riziko").
struct AgentExternalChangesCard: View {
    let paths: [String]
    let rescan: Bool
    let session: VaultSession
    @Environment(\.chrome) private var chrome

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Changed without your approval", systemImage: "exclamationmark.triangle.fill")
                .chromeFont(12.5, .semibold).foregroundStyle(chrome.dangerText)
            Text(
                "The agent changed these files with its own tools, not through Note62. Check them in the notes."
            )
            .chromeFont(12).foregroundStyle(chrome.muted).fixedSize(horizontal: false, vertical: true)
            ForEach(paths, id: \.self) { path in
                HStack(spacing: 8) {
                    Image(systemName: isNote(path) ? "doc.text" : "folder").font(.system(size: 11))
                        .foregroundStyle(chrome.muted).accessibilityHidden(true)
                    Text(path).chromeFont(12).foregroundStyle(chrome.text).lineLimit(2).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isNote(path) {
                        Button("Open") { session.open(path) }.controlSize(.small)
                    }
                }
            }
            if rescan {
                Text("The list may be incomplete: more files could have changed.")
                    .chromeFont(12).foregroundStyle(chrome.muted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(chrome.removedBackground.opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(chrome.border))
        .accessibilityElement(children: .contain)
    }

    private func isNote(_ path: String) -> Bool { path.lowercased().hasSuffix(".md") }
}

// MARK: - Choosing the agent

/// The agent of the conversation, chosen in the header: the direct API or an ACP agent of the settings.
struct AgentPicker: View {
    let model: AgentPanelModel
    let openSettings: () -> Void
    @Environment(AgentSettingsModel.self) private var settings
    @Environment(\.chrome) private var chrome

    var body: some View {
        Menu {
            Section("Direct API") {
                ForEach(model.providerChoices, id: \.self) { choice in
                    Button {
                        model.selectProvider(choice)
                    } label: {
                        if model.isSelected(choice) {
                            Label(ProviderTitle.text(choice), systemImage: "checkmark")
                        } else {
                            Text(ProviderTitle.text(choice))
                        }
                    }
                }
            }
            if !model.acpChoices.isEmpty {
                Section("Agents") {
                    ForEach(model.acpChoices, id: \.self) { choice in
                        Button {
                            model.selectBackend(choice)
                        } label: {
                            if choice == model.backend {
                                Label(title(choice), systemImage: "checkmark")
                            } else {
                                Text(title(choice))
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Agent Settings…", action: openSettings)
        } label: {
            HStack(spacing: 7) {
                Circle().fill(chrome.accent).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(name(model.backend)).chromeFont(13, .semibold).foregroundStyle(chrome.text).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(chrome.muted).accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(chrome.background, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(chrome.border))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(Text("Agent \(title(model.backend))"))
        .help("Choose the Agent")
    }

    private func name(_ backend: AgentBackend) -> String {
        switch backend {
        case .api:
            model.provider == .anthropic
                ? AgentSettingsModel.displayName(ofModel: settings.settings.model) : model.provider.displayName
        case .onDevice: QuickActionText.onDeviceName
        case .acp(let id): settings.acpAgent(id)?.name ?? id
        }
    }

    private func title(_ backend: AgentBackend) -> String {
        switch backend {
        case .api:
            if model.provider.isLocal { return String(localized: "\(name(backend)) · API · local") }
            return String(localized: "\(name(backend)) · API")
        case .onDevice:
            return String(localized: "\(name(backend)) · offline")
        case .acp:
            return String(localized: "\(name(backend)) · ACP · local")
        }
    }
}
