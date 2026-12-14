import AgentKit
import SharedUI
import SwiftUI
import ThemeKit

/// The strip above the composer that says how the connection to the remote agent of the conversation stands: while it
/// connects or waits for the server, after it dropped, and when the server or the settings do not let the agent be
/// used (docs/08, "Vzdálení agenti"). Nothing is shown for a local agent, or while the connection is fine.
struct AgentRemoteStatusStrip: View {
    let model: AgentPanelModel
    let openSettings: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        if case .remote = model.backend, let line = RemoteAgentText.status(model.remoteConnection.status) {
            let status = model.remoteConnection.status
            VStack(spacing: 0) {
                chrome.hairline.frame(height: 1)
                HStack(spacing: 8) {
                    if isWaiting(status) {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                            .foregroundStyle(chrome.danger).accessibilityHidden(true)
                    }
                    Text(line).chromeFont(11).foregroundStyle(isWaiting(status) ? chrome.muted : chrome.dangerText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if case .refused(let issue) = status, issue.needsSettings {
                        Button("Open Settings…", action: openSettings)
                            .buttonStyle(AppButtonStyle(.secondary, palette: chrome)).controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func isWaiting(_ status: RemoteAgentStatus) -> Bool {
        switch status {
        case .connecting, .reconnecting: true
        case .idle, .connected, .disconnected, .refused: false
        }
    }
}
