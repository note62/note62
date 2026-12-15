import AgentKit
import Foundation
import VaultKit

// What the panel knows about the protected notes (locked, in a protected folder) while an ACP agent works, and the
// errors that come before a conversation with it starts. The agent itself is not restricted (docs/08, "Plná práva").

extension AgentPanelModel {
    /// The notes and folders protected by a password now.
    func protectedPaths() -> Set<String> { protectedPathsSource() }

    /// `protectedPaths()` without walking the tree of the vault again for every event of the agent (a tool call, a
    /// permission request), which on a large vault kept the main actor busy. Read again when the session's tree
    /// changes (observation) and by `applySettings()`.
    func cachedProtectedPaths() -> Set<String> {
        if let protectedCache { return protectedCache }
        protectedReads += 1
        let value = withObservationTracking {
            protectedPathsSource()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.protectedCache = nil }
        }
        protectedCache = value
        return value
    }
}

/// What goes wrong before a conversation with an ACP agent starts.
enum ACPPanelError: Error, Equatable {
    case agentMissing
}
