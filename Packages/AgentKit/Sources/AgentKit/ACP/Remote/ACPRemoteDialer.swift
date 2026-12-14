import Foundation

/// Opens one connection to a remote agent: the upgrade with the token in the header, then the hello of the server
/// (docs/08, "Vzdálení agenti"). The result is a transport, or an error that says whether trying again makes sense.
enum ACPRemoteDialer {
    /// How a connection is made: the network, the limits and the clock (injected in tests).
    struct Environment {
        let connector: any ACPRemoteSocketConnector
        let options: ACPRemoteOptions
        let sleep: @Sendable (TimeInterval) async -> Void
    }

    static func dial(
        endpoint: ACPRemoteEndpoint, token: String?, policy: ACPRemotePolicy, environment: Environment
    ) async throws -> ACPRemoteTransport {
        let (connector, options, sleep) = (environment.connector, environment.options, environment.sleep)
        guard let token = token?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty else {
            throw ACPRemoteLinkError.authenticationFailed(.missingToken)
        }
        guard ACPRemoteEndpoint.isValidToken(token) else {
            throw ACPRemoteLinkError.authenticationFailed(.invalidToken)
        }
        let socket: any ACPRemoteSocket
        do {
            socket = try await connector.connect(
                endpoint.request(token: token), maxMessageBytes: options.maxMessageBytes)
        } catch {
            throw classify(error)
        }
        let info: ACPRemoteServerInfo
        do {
            info = try await withTaskCancellationHandler {
                try await greeting(of: socket, timeout: options.helloTimeout, sleep: sleep)
            } onCancel: {
                socket.close(code: ACPRemoteCloseCode.goingAway)
            }
            // A server that cannot enforce the policy is not given the agent at all.
            guard info.enforcesPermission, info.enforcesExcludedFolders else {
                throw ACPRemoteLinkError.failed(.missingCapabilities)
            }
            try await socket.send(configuration(policy))
        } catch {
            socket.close(code: ACPRemoteCloseCode.goingAway)
            if Task.isCancelled { throw CancellationError() }
            throw classify(error)
        }
        return ACPRemoteTransport(socket: socket, info: info, options: options, sleep: sleep)
    }

    /// Whether the failure is a refusal of the token (not tried again) or something that may pass.
    static func classify(_ error: any Error) -> any Error {
        if error is CancellationError { return error }
        if let link = error as? ACPRemoteLinkError { return link }
        switch error as? ACPRemoteSocketError {
        case .handshakeRejected(let status) where status == 401 || status == 403:
            return ACPRemoteLinkError.authenticationFailed(.rejected(status: status))
        case .handshakeRejected(let status):
            return ACPRemoteLinkError.failed(.rejected(status: status))
        case .closed(let code?) where code == ACPRemoteCloseCode.unauthorized:
            return ACPRemoteLinkError.authenticationFailed(.rejected(status: 401))
        case .closed(let code?) where code == ACPRemoteCloseCode.forbidden:
            return ACPRemoteLinkError.authenticationFailed(.rejected(status: 403))
        case .closed(let code):
            return ACPRemoteLinkError.failed(.closed(code: code))
        case .failed, nil:
            return ACPRemoteLinkError.failed(.unreachable)
        }
    }

    /// The first message of the client after the hello: the policy the server has to enforce.
    static func configuration(_ policy: ACPRemotePolicy) -> String {
        JSONValue.object([
            "event": "configure", "permission": .string(policy.permission.rawValue),
            "excludedFolders": .array(policy.excludedFolders.map { .string($0) }),
            // The events this client understands; a server sends no other.
            "events": .array([.string(ACPRemoteConflict.eventName)]),
        ]).text
    }

    /// Reads the first message, `{"event":"hello","protocol":1,"permissions":true,"excludedFolders":true}`, within
    /// the timeout.
    private static func greeting(
        of socket: any ACPRemoteSocket, timeout: TimeInterval, sleep: @escaping @Sendable (TimeInterval) async -> Void
    ) async throws -> ACPRemoteServerInfo {
        try await withThrowingTaskGroup(of: ACPRemoteServerInfo?.self) { group in
            group.addTask {
                let frame = try await socket.receive()
                guard case .text(let text) = frame, let hello = JSONValue.parse(Data(text.utf8)),
                    hello["event"]?.stringValue == "hello"
                else { throw ACPRemoteLinkError.failed(.protocolViolation) }
                guard hello["protocol"]?.intValue == ACPRemoteEndpoint.protocolVersion else {
                    throw ACPRemoteLinkError.failed(.unsupportedProtocol)
                }
                return ACPRemoteServerInfo(
                    protocolVersion: ACPRemoteEndpoint.protocolVersion,
                    enforcesPermission: hello["permissions"] == true,
                    enforcesExcludedFolders: hello["excludedFolders"] == true)
            }
            group.addTask {
                await sleep(timeout)
                if Task.isCancelled { return nil }
                // Closed before the throw: a read of the real socket ends only when the socket does, and the group
                // waits for it.
                socket.close(code: ACPRemoteCloseCode.goingAway)
                throw ACPRemoteLinkError.failed(.noGreeting)
            }
            defer { group.cancelAll() }
            guard let info = try await group.next() ?? nil else { throw CancellationError() }
            return info
        }
    }
}
