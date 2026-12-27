import AgentKit
import Foundation

/// The texts of the remote agents: what the test says and what the panel shows while the link is down. They are
/// looked up in the string catalog of the app. Nothing here can hold the token: the states carry only codes.
public enum RemoteAgentText {
    public static func address(_ error: ACPRemoteAddressError) -> String {
        switch error {
        case .empty: String(localized: "Enter the address of the server.")
        case .malformed: String(localized: "The address is not valid.")
        case .unsupportedScheme: String(localized: "Use an address that starts with wss://.")
        case .insecure:
            String(localized: "An unencrypted address (ws://, http://) works only for this computer. Use wss://.")
        case .hasCredentials:
            String(localized: "The address must not contain a user name or a password. Enter the token below.")
        case .hasQuery: String(localized: "The address must not contain a query. Enter the token below.")
        case .hasFragment: String(localized: "The address must not contain a fragment (#).")
        case .missingHost: String(localized: "The address has no host name.")
        case .invalidAgentID:
            String(localized: "The agent name may contain only letters, digits, dot, dash and underscore.")
        }
    }

    public static func authentication(_ failure: ACPRemoteAuthFailure) -> String {
        switch failure {
        case .missingToken: String(localized: "No token is stored for this agent.")
        case .invalidToken:
            String(localized: "The stored token contains characters that cannot be sent. Enter it again.")
        case .rejected(403):
            String(localized: "The server accepted the token but does not allow this agent or vault.")
        case .rejected:
            String(localized: "The server refused the token. Check that it is correct and has not expired.")
        }
    }

    public static func failure(_ failure: ACPRemoteFailure) -> String {
        switch failure {
        case .unreachable: String(localized: "The server cannot be reached. Check the address and the network.")
        case .rejected(let status):
            String(localized: "The server refused the connection (\(status)). Check the address.")
        case .closed: String(localized: "The server closed the connection.")
        case .noGreeting: String(localized: "The server did not answer in time. It may not be a Note62 agent server.")
        case .unsupportedProtocol:
            String(localized: "The server speaks another version of the protocol. Update Note62 or the server.")
        case .protocolViolation: String(localized: "The server sent something Note62 does not accept.")
        case .connectionLost: String(localized: "The connection was lost.")
        case .encryptionKeyMissing:
            String(
                localized: "The key of the encrypted vault is not on this device. Set up the synchronization again.")
        }
    }

    public static func outcome(_ outcome: RemoteAgentTestOutcome) -> String {
        switch outcome {
        case .ready(let name, _):
            name.map { String(localized: "Connected. The agent “\($0)” answers.") }
                ?? String(localized: "Connected. The agent answers.")
        case .invalidAddress(let error): address(error)
        case .authenticationFailed(let reason): authentication(reason)
        case .unreachable(let reason): failure(reason)
        case .incompatible: String(localized: "The agent speaks another version of ACP than this Note62.")
        case .agentFailed: String(localized: "The server did not start the agent or it did not answer in time.")
        }
    }

    /// The state of the link of the conversation as one line; `nil` when there is nothing to say (idle, connected).
    public static func link(_ state: ACPRemoteState) -> String? {
        switch state {
        case .idle, .connected, .ended: nil
        case .connecting(attempt: 1): String(localized: "Connecting to the agent…")
        case .connecting(let attempt): String(localized: "Connecting to the agent (attempt \(attempt))…")
        case .authenticationFailed(let reason): authentication(reason)
        case .disconnected(let reason), .failed(let reason): failure(reason)
        case .reconnecting(_, let seconds, let reason):
            String(localized: "\(failure(reason)) Trying again in \(Int(seconds.rounded(.up))) s.")
        }
    }
}
