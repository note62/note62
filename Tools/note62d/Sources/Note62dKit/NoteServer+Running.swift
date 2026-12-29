import Hummingbird
import HummingbirdCore
import HummingbirdWebSocket
import NIOCore
import ServiceLifecycle

extension NoteServer {
    // MARK: Running

    /// Serves until the process gets SIGINT or SIGTERM. The vaults are indexed in the background.
    public func run() async throws {
        let application = makeApplication()
        log(
            "listening on \(configuration.host):\(configuration.port), vaults: "
                + services.map(\.name).joined(separator: ", "))
        let indexing = Task { await indexAndWatch() }
        defer { indexing.cancel() }
        do {
            // A stop that does not end by itself is cut short: what still runs is cancelled.
            var configuration = ServiceGroupConfiguration(
                services: [.init(service: application)], gracefulShutdownSignals: [.sigterm, .sigint],
                logger: application.logger)
            configuration.maximumGracefulShutdownDuration = .seconds(30)
            try await ServiceGroup(configuration: configuration).run()
        } catch {
            await stopAgents()
            throw error
        }
        await stopAgents()
    }

    /// The server stops: every agent is ended and the changes they made are applied before the process goes on.
    func stopAgents() async {
        await agents.terminateAll()
        await agents.drain()
    }

    /// The HTTP application over ``router()``, listening where the configuration says. The notifications of changes
    /// (`.note62d/notify`) are WebSockets, upgraded by ``webSocketRouter()`` before the request reaches the router.
    public func makeApplication() -> some ApplicationProtocol {
        let webSocketResponder = webSocketRouter().buildResponder()
        let timeout = firstRequestTimeout
        return Application(
            router: router(),
            server: HTTPServerBuilder { responder in
                FirstRequestChannel(
                    base: HTTP1WebSocketUpgradeChannel(
                        responder: responder, webSocketResponder: webSocketResponder,
                        // A message of the remote agent is one frame, up to the largest message of the protocol.
                        configuration: .init(ws: .init(maxFrameSize: ACPConfiguration.maxMessageBytes + 4096))),
                    timeout: timeout)
            },
            configuration: .init(
                address: .hostname(configuration.host, port: configuration.port), serverName: "note62d"),
            onServerRunning: { [agents] channel in agents.listeningPort = channel.localAddress?.port })
    }
}
