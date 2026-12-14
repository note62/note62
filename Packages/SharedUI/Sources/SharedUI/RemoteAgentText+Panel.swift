import AgentKit
import Foundation

extension RemoteAgentText {
    /// A reason a remote agent cannot be used, as one sentence (in the transcript and in the strip of the panel).
    public static func issue(_ issue: RemoteAgentIssue) -> String {
        switch issue {
        case .invalidAddress(let error): address(error)
        case .authentication(let reason): authentication(reason)
        case .notOffered:
            String(
                localized: """
                    The server does not offer an agent at this address. Check the address, and that the server has an \
                    agent set up.
                    """)
        case .notIsolated:
            String(
                localized: """
                    The agent on the server is not isolated, so the server cannot enforce the permission level and the \
                    excluded folders. Note62 does not use it. Ask whoever runs the server.
                    """)
        case .incompatible:
            String(localized: "The server speaks another version of the protocol. Update Note62 or the server.")
        case .agentNotStarted: String(localized: "The server could not start the agent.")
        case .failure(let reason): failure(reason)
        case .sessionEnded:
            String(
                localized: """
                    The connection to the agent was lost. Send a message to connect again: the conversation goes on, \
                    and the agent gets it as context if it cannot take up the old session.
                    """)
        case .settingsChanged:
            String(
                localized: """
                    The address or the agent of the server changed. Send a message to connect to the new one: the \
                    conversation goes on, and the agent gets it as context.
                    """)
        case .notSynchronized:
            String(
                localized: """
                    Your latest changes could not be synchronized, so the agent on the server would work with an \
                    older copy of the notes. Check the synchronization and send the message again.
                    """)
        }
    }

    /// The state of the connection as one line for the strip above the composer; `nil` when there is nothing to say.
    public static func status(_ status: RemoteAgentStatus) -> String? {
        switch status {
        case .idle, .connected: nil
        case .connecting(attempt: 1): String(localized: "Connecting to the agent…")
        case .connecting(let attempt): String(localized: "Connecting to the agent (attempt \(attempt))…")
        case .reconnecting(_, let seconds, let reason):
            String(localized: "\(issue(RemoteAgentIssue(reason))) Trying again in \(seconds) s.")
        case .disconnected(let reason):
            String(localized: "\(issue(RemoteAgentIssue(reason))) Send a message to connect again.")
        case .refused(let reason): issue(reason)
        }
    }
}
