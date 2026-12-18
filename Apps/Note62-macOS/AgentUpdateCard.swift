import AgentKit
import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// The card above the conversation that says a newer version of the local npm agent is out (#813) and offers the
/// command that installs it. The application installs nothing.
struct AgentUpdateCard: View {
    let model: AgentPanelModel
    @Environment(\.chrome) private var chrome
    @State private var copied = false

    var body: some View {
        if let notice = model.agentUpdate {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top, spacing: 6) {
                        AppIconView(.info, size: 12).foregroundStyle(chrome.accent).padding(.top, 2)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Agent update available").chromeFont(12, .medium).foregroundStyle(chrome.text)
                            Text(verbatim: "\(notice.package): \(notice.installed) → \(notice.latest)")
                                .chromeFont(11).foregroundStyle(chrome.muted).textSelection(.enabled)
                        }
                        Spacer(minLength: 0)
                        Button {
                            model.dismissAgentUpdate()
                        } label: {
                            AppIconView(.close, size: 12).foregroundStyle(chrome.muted)
                        }
                        .buttonStyle(.plain)
                        .help("Dismiss")
                        .accessibilityLabel(Text("Dismiss"))
                    }
                    HStack(spacing: 6) {
                        Text(verbatim: notice.installCommand)
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(chrome.text)
                            .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(notice.installCommand, forType: .string)
                            copied = true
                        } label: {
                            AppIconView(copied ? .check : .copy, size: 12).foregroundStyle(chrome.muted)
                        }
                        .buttonStyle(.plain)
                        .help("Copy command")
                        .accessibilityLabel(Text("Copy command"))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(chrome.hairline.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                chrome.hairline.frame(height: 1)
            }
            .onChange(of: notice) { copied = false }
        }
    }
}

extension AgentPanelModel {
    /// Turns on the check for a newer version of the agent (the registry of npm, at most once a day) and returns the
    /// model.
    func checkingForAgentUpdates() -> AgentPanelModel {
        updateChecker = ACPAgentUpdateChecker()
        return self
    }
}
