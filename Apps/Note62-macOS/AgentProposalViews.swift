import AgentKit
import SharedUI
import SwiftUI

// MARK: - Proposals

struct ProposalCard: View {
    let proposal: EditProposal
    let problem: ProposalProblem?
    let isBusy: Bool
    let model: AgentPanelModel
    let session: VaultSession
    @Environment(\.chrome) private var frameChrome

    /// The card draws its own background: it has the general palette, not the one of the part it lies in.
    private var chrome: ChromePalette { frameChrome.scoped(to: .page) }

    var body: some View {
        VStack(spacing: 0) {
            header
            chrome.hairline.opacity(0.6).frame(height: 1)
            DiffView(diff: proposal.diff)
            footer
        }
        .background(chrome.background)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(chrome.border))
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        let name = AgentNames.title(of: proposal.path)
        return proposal.kind == .create
            ? String(localized: "New note · \(name)") : String(localized: "Proposed change · \(name)")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                AppIconView(proposal.kind == .create ? .noteAdd : .edit, size: 13).foregroundStyle(chrome.accent)
                    .accessibilityHidden(true)
                Text(title).chromeFont(11.5, .semibold).foregroundStyle(chrome.text).lineLimit(1)
            }
            if !proposal.summary.isEmpty {
                Text(proposal.summary).chromeFont(11).foregroundStyle(chrome.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch proposal.status {
            case .pending:
                HStack(spacing: 8) {
                    Button {
                        Task { await model.reject(proposal.id) }
                    } label: {
                        Text("Reject").chromeFont(11.5, .semibold).frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(CardButtonStyle(prominent: false))
                    Button {
                        Task { await model.approve(proposal.id) }
                    } label: {
                        Text("Approve and Write").chromeFont(11.5, .semibold).frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(CardButtonStyle(prominent: true))
                }
                .disabled(isBusy)
            case .applied:
                HStack {
                    Label("Written to the note", icon: .checkCircle)
                        .chromeFont(11.5, .medium).foregroundStyle(chrome.addedText)
                    Spacer()
                    Button("Open Note") { session.open(proposal.path) }.controlSize(.small)
                }
            case .rejected:
                Label("Rejected", icon: .closeCircle).chromeFont(11.5, .medium).foregroundStyle(chrome.muted)
            case .conflicted:
                Label {
                    Text(
                        proposal.kind == .create
                            ? "A note with this name appeared meanwhile. Nothing was written."
                            : "The note changed since this proposal. Nothing was written. Ask the agent again.")
                } icon: {
                    AppIconView(.alert)
                }
                .chromeFont(11.5, .medium).foregroundStyle(chrome.dangerText)
            }
            if let problem {
                Text(Self.text(of: problem)).chromeFont(11).foregroundStyle(chrome.dangerText)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { chrome.hairline.opacity(0.6).frame(height: 1) }
    }

    private static func text(of problem: ProposalProblem) -> String {
        switch problem {
        case .notAllowed: String(localized: "The agent may no longer change this note (locked or excluded).")
        case .writeFailed(let detail): String(localized: "The note could not be written: \(detail)")
        case .noteNotSaved: String(localized: "The note is open with changes that could not be saved. Save it first.")
        }
    }
}

private struct CardButtonStyle: ButtonStyle {
    let prominent: Bool
    @Environment(\.chrome) private var frameChrome

    /// The card draws its own background: it has the general palette, not the one of the part it lies in.
    private var chrome: ChromePalette { frameChrome.scoped(to: .page) }
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(prominent ? Color.white : chrome.text)
            .background(
                prominent ? chrome.accent : chrome.background,
                in: RoundedRectangle(cornerRadius: 8)
            )
            .overlay {
                if !prominent { RoundedRectangle(cornerRadius: 8).strokeBorder(chrome.border) }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// The changed lines of a proposal in the monospaced system font, red and green as in the design.
struct DiffView: View {
    let diff: [DiffLine]
    /// The card shows a part of a long diff; whoever approves has to be able to see all of it.
    @State private var showsAll = false
    @Environment(\.chrome) private var frameChrome

    /// The card draws its own background: it has the general palette, not the one of the part it lies in.
    private var chrome: ChromePalette { frameChrome.scoped(to: .page) }

    private var summary: ProposalDiffSummary {
        showsAll ? ProposalDiffSummary(diff, maxRows: .max) : ProposalDiffSummary(diff)
    }

    var body: some View {
        let summary = summary
        VStack(alignment: .leading, spacing: 0) {
            ForEach(summary.rows) { row in
                switch row {
                case .line(_, let line):
                    Text(verbatim: Self.prefix(line.kind) + line.text)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(foreground(line.kind))
                        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                        .padding(.horizontal, 12)
                        .background(background(line.kind))
                        .accessibilityLabel(Text(Self.spoken(line)))
                case .gap(_, let count):
                    Text("\(count) unchanged lines")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(chrome.muted)
                        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                        .padding(.horizontal, 12)
                }
            }
            if summary.omitted > 0 {
                Button {
                    showsAll = true
                } label: {
                    Text("\(summary.omitted) more lines")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(chrome.accentText)
                        .frame(minHeight: 20)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .help("Show all changed lines")
            }
        }
        .padding(.vertical, 8)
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
        case .added: chrome.addedText
        case .removed: chrome.removedText
        case .same: chrome.muted
        }
    }

    private func background(_ kind: DiffKind) -> Color {
        switch kind {
        case .added: chrome.addedBackground
        case .removed: chrome.removedBackground
        case .same: .clear
        }
    }
}
