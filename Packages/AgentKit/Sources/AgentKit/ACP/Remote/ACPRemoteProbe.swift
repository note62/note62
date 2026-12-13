import Foundation

/// The result of a test of the connection (the button "Test connection" of the settings). It says only whether the
/// agent answers: no prompt is sent, so no model is asked anything.
public enum ACPRemoteProbeResult: Sendable, Equatable {
    /// The server let the client in and the agent answered `initialize` with this version of ACP.
    case ready(agentName: String?, agentVersion: String?)
    case authenticationFailed(ACPRemoteAuthFailure)
    case unreachable(ACPRemoteFailure)
    /// The agent speaks another version of ACP than the client.
    case incompatible(agentProtocolVersion: Int)
    /// The agent did not answer `initialize` in time or answered nonsense.
    case agentFailed
}

/// Connects once (without trying again), asks the agent `initialize` with no capabilities of the client (no files,
/// no terminal) and closes the connection.
public enum ACPRemoteProbe {
    private struct Refusing: ACPMessageHandler {
        func handleRequest(method: String, params: JSONValue?) async throws -> JSONValue {
            throw ACPError.rpc(code: ACPErrorCode.methodNotFound, message: "Method not found: \(method)")
        }
        func handleNotification(method: String, params: JSONValue?) async {}
    }

    public static func run(
        endpoint: ACPRemoteEndpoint, token: String?, policy: ACPRemotePolicy = ACPRemotePolicy(),
        connector: any ACPRemoteSocketConnector, options: ACPRemoteOptions = ACPRemoteOptions(),
        initializeTimeout: TimeInterval = 15,
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) async -> ACPRemoteProbeResult {
        let transport: ACPRemoteTransport
        do {
            transport = try await ACPRemoteDialer.dial(
                endpoint: endpoint, token: token, policy: policy,
                environment: .init(connector: connector, options: options, sleep: sleep))
        } catch ACPRemoteLinkError.authenticationFailed(let reason) {
            return .authenticationFailed(reason)
        } catch ACPRemoteLinkError.failed(let reason) {
            return .unreachable(reason)
        } catch {
            return .unreachable(.unreachable)
        }
        let connection = ACPConnection(transport: transport)
        await connection.start(handler: Refusing())
        let outcome = await initialize(connection, timeout: initializeTimeout, sleep: sleep)
        let ended = transport.endReason
        await connection.close()
        if case .authRevoked(let reason)? = ended { return .authenticationFailed(reason) }
        return outcome
    }

    private static func initialize(
        _ connection: ACPConnection, timeout: TimeInterval, sleep: @escaping @Sendable (TimeInterval) async -> Void
    ) async -> ACPRemoteProbeResult {
        let params: JSONValue = [
            "protocolVersion": .int(acpProtocolVersion),
            "clientCapabilities": ["fs": ["readTextFile": false, "writeTextFile": false], "terminal": false],
            "clientInfo": ["name": "note62", "title": "Note62", "version": "0"],
        ]
        let reply: JSONValue? = await withTaskGroup(of: JSONValue?.self) { group in
            group.addTask { try? await connection.request("initialize", params) }
            group.addTask {
                await sleep(timeout)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
        guard let reply, let version = reply["protocolVersion"]?.intValue else { return .agentFailed }
        guard version == acpProtocolVersion else { return .incompatible(agentProtocolVersion: version) }
        return .ready(
            agentName: reply["agentInfo"]?["title"]?.stringValue ?? reply["agentInfo"]?["name"]?.stringValue,
            agentVersion: reply["agentInfo"]?["version"]?.stringValue)
    }
}
