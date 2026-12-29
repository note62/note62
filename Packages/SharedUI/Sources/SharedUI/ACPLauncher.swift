import AgentKit
import Foundation

/// A started agent: the channel to it and what the panel needs to end it and to explain its failure.
public struct ACPLaunchedAgent: Sendable {
    public let transport: any ACPTransport
    /// The end of the standard error of the agent, for the message "the agent exited".
    public let errorTail: @Sendable () -> String
    /// Ends the agent (closes its input, then terminates it).
    public let terminate: @Sendable () async -> Void
    /// The agent runs on a server over a connection (docs/08, "Vzdálení agenti"), not as a process of this Mac.
    public let isRemote: Bool
    /// The server of a remote agent gives it the Note62 tools itself.
    public let hasServerNoteTools: Bool

    public init(
        transport: any ACPTransport, errorTail: @escaping @Sendable () -> String = { "" }, isRemote: Bool = false,
        terminate: @escaping @Sendable () async -> Void,
        hasServerNoteTools: Bool = false
    ) {
        self.transport = transport
        self.errorTail = errorTail
        self.isRemote = isRemote
        self.terminate = terminate
        self.hasServerNoteTools = hasServerNoteTools
    }
}

/// Starts an agent in the given working directory (the vault root). Tests and screenshots pass a scripted agent
/// instead of a process.
public typealias ACPAgentLauncher =
    @Sendable (_ command: ACPAgentCommand, _ workingDirectory: URL) async throws ->
    ACPLaunchedAgent

public enum ACPLauncher {
    /// The real launcher: a process on a Mac (`ACPAgentProcess`, PATH from the login shell); it fails in the App
    /// Sandbox and everywhere but macOS (docs/08).
    public static let system: ACPAgentLauncher = system(isDirectBuild: false)

    /// The real launcher of a build; the direct version (`NOTE62_DIRECT`) ignores the sandbox variable, the same
    /// as `ACPSupport.isSandboxed(isDirectBuild:)`.
    public static func system(isDirectBuild: Bool) -> ACPAgentLauncher {
        { command, directory in
            #if os(macOS)
            let process = try await ACPAgentProcess.launch(
                command, workingDirectory: directory, isDirectBuild: isDirectBuild)
            return ACPLaunchedAgent(
                transport: process.transport, errorTail: { process.errorOutputTail },
                terminate: { await process.terminate() })
            #else
            throw ACPError.launchFailed("Local agents run only on a Mac.")
            #endif
        }
    }
}
