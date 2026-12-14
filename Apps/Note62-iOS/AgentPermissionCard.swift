import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

/// The question of an ACP agent (`session/request_permission`): what it wants to run or touch and the choices it
/// offers (docs/08). A remote agent asks even for a read, and the turn waits for the answer.
struct AgentPermissionCardView: View {
    let card: AgentPermissionCard
    let model: AgentPanelModel
    @Environment(\.themePalette) private var palette

    private func kind(of option: AgentPermissionCard.Option) -> AppButtonStyle.Kind {
        option.allows ? .primary : .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("The agent asks for permission", systemImage: "hand.raised.fill")
                .font(.subheadline.weight(.semibold))
            if !card.title.isEmpty {
                Text(card.title).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let detail = card.detail, detail != card.title {
                // The whole of it, as the agent wrote it: the person decides on what will run, not on a part of it.
                ScrollView(.vertical) {
                    Text(detail).font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(maxHeight: 160)
                .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
            }
            switch card.state {
            case .pending:
                VStack(spacing: 6) {
                    ForEach(card.options) { option in
                        Button {
                            model.answerPermission(card.id, option: option.id)
                        } label: {
                            Text(verbatim: option.name).frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .buttonStyle(TouchButtonStyle(base: AppButtonStyle(kind(of: option), palette: palette)))
                    }
                }
            case .chosen(let id):
                let option = card.options.first { $0.id == id }
                Label(
                    String(localized: "Your answer: \(option?.name ?? id)"),
                    systemImage: option?.allows == true ? "checkmark.circle.fill" : "xmark.circle"
                )
                .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
            case .cancelled:
                Label("Not answered", systemImage: "minus.circle").font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(.separator)))
        .accessibilityElement(children: .contain)
    }
}
