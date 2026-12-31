import AgentKit
import SharedUI
import SwiftUI

/// A change the agent proposes: the diff and the buttons to reject or approve it. Nothing is written before the
/// person approves (docs/08).
struct AgentProposalCard: View {
    let proposal: EditProposal
    let problem: ProposalProblem?
    let isBusy: Bool
    let model: AgentPanelModel
    @Environment(\.themePalette) private var palette
    @Environment(\.isOnColoredPanel) private var isOnColoredPanel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            AgentDiffView(diff: proposal.diff)
            Divider()
            footer
        }
        .background(isOnColoredPanel ? .clear : Color(.secondarySystemGroupedBackground))
        .clipShape(palette.rect(12))
        .overlay(palette.rect(12).strokeBorder(isOnColoredPanel ? palette.border : Color(.separator)))
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        let name = AgentNames.title(of: proposal.path)
        return proposal.kind == .create
            ? String(localized: "New note · \(name)") : String(localized: "Proposed change · \(name)")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, icon: proposal.kind == .create ? .noteAdd : .edit)
                .font(.subheadline.weight(.semibold)).lineLimitForTextSize()
            if !proposal.summary.isEmpty {
                Text(proposal.summary).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch proposal.status {
            case .pending:
                HStack(spacing: 10) {
                    Button("Reject") { Task { await model.reject(proposal.id) } }
                        .buttonStyle(.bordered)
                    Button("Approve and Write") { Task { await model.approve(proposal.id) } }
                        .prominentButton()
                }
                .frame(maxWidth: .infinity)
                .disabled(isBusy)
            case .applied:
                Label("Written to the note", icon: .checkCircle)
                    .font(.footnote.weight(.medium)).foregroundStyle(.stateSuccess)
            case .rejected:
                Label("Rejected", icon: .closeCircle).font(.footnote).foregroundStyle(.secondary)
            case .conflicted:
                Label(
                    proposal.kind == .create
                        ? "A note with this name appeared meanwhile. Nothing was written."
                        : "The note changed since this proposal. Nothing was written. Ask the agent again.",
                    icon: .alert
                )
                .font(.footnote).foregroundStyle(.stateDanger)
            }
            if let problem { Text(Self.text(of: problem)).font(.footnote).foregroundStyle(.stateDanger) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func text(of problem: ProposalProblem) -> String {
        switch problem {
        case .notAllowed: String(localized: "The agent may no longer change this note (locked or excluded).")
        case .writeFailed(let detail): String(localized: "The note could not be written: \(detail)")
        case .noteNotSaved: String(localized: "The note is open with changes that could not be saved. Save it first.")
        }
    }
}

/// The changed lines of a proposal in a monospaced font, red and green. A long diff is cut; whoever approves can
/// show all of it.
private struct AgentDiffView: View {
    @Environment(\.stateColors) private var states
    @Environment(\.themePalette) private var palette
    @Environment(\.isOnColoredPanel) private var isOnColoredPanel
    let diff: [DiffLine]
    @State private var showsAll = false

    var body: some View {
        let summary = showsAll ? ProposalDiffSummary(diff, maxRows: .max) : ProposalDiffSummary(diff)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(summary.rows) { row in
                switch row {
                case .line(_, let line):
                    Text(verbatim: Self.prefix(line.kind) + line.text)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(foreground(line.kind))
                        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                        .padding(.horizontal, 12)
                        .background(background(line.kind))
                        .accessibilityLabel(Text(Self.spoken(line)))
                case .gap(_, let count):
                    Text("\(count) unchanged lines")
                        .font(.system(.footnote, design: .monospaced)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                        .padding(.horizontal, 12)
                }
            }
            if summary.omitted > 0 {
                Button("\(summary.omitted) more lines") { showsAll = true }
                    .font(.system(.footnote, design: .monospaced))
                    .padding(.horizontal, 12).frame(minHeight: 32)
            }
        }
        .padding(.vertical, 6)
        .textSelection(.enabled)
    }

    private static func prefix(_ kind: DiffKind) -> String {
        switch kind {
        case .added: "+ "
        case .removed: "- "
        case .same: "  "
        }
    }

    private static func spoken(_ line: DiffLine) -> String {
        switch line.kind {
        case .added: String(localized: "Added: \(line.text)")
        case .removed: String(localized: "Removed: \(line.text)")
        case .same: line.text
        }
    }

    private func foreground(_ kind: DiffKind) -> Color {
        switch kind {
        case .added: states.success
        case .removed: states.danger
        case .same: isOnColoredPanel ? palette.muted : .secondary
        }
    }

    private func background(_ kind: DiffKind) -> Color {
        switch kind {
        case .added: states.success.opacity(0.12)
        case .removed: states.danger.opacity(0.12)
        case .same: .clear
        }
    }
}
