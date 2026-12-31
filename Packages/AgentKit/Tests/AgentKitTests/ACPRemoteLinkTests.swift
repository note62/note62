import Foundation
import Testing

@testable import AgentKit

private func isReconnecting(_ state: ACPRemoteState) -> Bool {
    if case .reconnecting = state { true } else { false }
}

private func isAuthFailure(_ state: ACPRemoteState) -> Bool {
    if case .authenticationFailed = state { true } else { false }
}

private func isFailed(_ state: ACPRemoteState) -> Bool {
    if case .failed = state { true } else { false }
}

private func isDisconnected(_ state: ACPRemoteState) -> Bool {
    if case .disconnected = state { true } else { false }
}

private func readyConnector(_ connector: FakeConnector) -> FakeSocket {
    let socket = FakeSocket()
    socket.hello()
    connector.enqueue(socket)
    return socket
}

private func socket(_ prepare: (FakeSocket) -> Void) -> FakeSocket {
    let socket = FakeSocket()
    prepare(socket)
    return socket
}

/// Waits until `count` calls of `open()` wait on the link.
private func waitForWaiters(_ link: ACPRemoteLink, _ count: Int = 1) async {
    while await link.waiting < count { await Task.yield() }
}

@Suite("ACP remote link: connecting")
struct ACPRemoteLinkConnectTests {
    @Test func theServerIsToldTheLanguageOfTheApp() async throws {
        var options = LinkRig.defaultOptions
        options.language = .czech
        let rig = try LinkRig.make(options: options)
        let server = readyConnector(rig.connector)
        let transport = try await rig.link.open()
        #expect(server.configuration?["language"]?.stringValue == "cs")
        await transport.close()
    }

    @Test func connectsWithTheTokenInTheHeaderAndSendsTheConfiguration() async throws {
        let rig = try LinkRig.make(agent: "claude")
        let server = readyConnector(rig.connector)
        let transport = try await rig.link.open()
        await rig.states.wait { $0 == .connected }

        #expect(rig.states.all == [.idle, .connecting(attempt: 1), .connected])
        let request = try #require(rig.connector.requests.first)
        #expect(request.headers["Authorization"] == "Bearer \(remoteToken)")
        #expect(request.headers["X-Note62-Agent"] == "claude")
        #expect(!request.url.absoluteString.contains(remoteToken))
        #expect(rig.connector.maxMessageBytes == [ACPRemoteOptions().maxMessageBytes])
        let configuration = try #require(server.configuration)
        // Full rights: no excluded folders go to the server; `permission` is only for an older server that asks for it.
        #expect(configuration["permission"]?.stringValue == "write")
        #expect(configuration["excludedFolders"] == nil)
        // The client says which events it understands, so an older server is not asked for more.
        #expect(configuration["events"] == ["conflict"])
        #expect(configuration["language"] == nil, "no language was given")
        #expect(server.sent.first == configuration.text)
        #expect(transport.serverInfo == ACPRemoteServerInfo(protocolVersion: 1))
        await transport.close()
        await rig.link.close()
    }

    @Test func aServerThatAnnouncesNoEnforcementIsUsedAllTheSame() async throws {
        // An older server said `false` for what it does not enforce; the agent has full rights now (docs/08), so the
        // client no longer asks for those promises.
        for hello in [
            #"{"event":"hello","protocol":1,"permissions":false,"excludedFolders":false,"drafts":false}"#,
            #"{"event":"hello","protocol":1}"#,
        ] {
            let rig = try LinkRig.make()
            let socket = FakeSocket()
            socket.push(hello)
            rig.connector.enqueue(socket)
            let transport = try await rig.link.open()
            await rig.states.wait { $0 == .connected }
            #expect(socket.configuration != nil)
            await transport.close()
            await rig.link.close()
        }
    }

    @Test func aRefusedUpgradeIsAnAuthenticationFailureAndIsNotRepeated() async throws {
        for status in [401, 403] {
            let rig = try LinkRig.make()
            rig.connector.enqueue(socket { $0.reject(status: status) })
            let failure = await #expect(throws: ACPRemoteLinkError.self) { try await rig.link.open() }
            #expect(failure == .authenticationFailed(.rejected(status: status)))
            await rig.states.wait(isAuthFailure)
            #expect(rig.states.all.last == .authenticationFailed(.rejected(status: status)))
            #expect(rig.connector.requests.count == 1)
            let pauses = await rig.sleeper.count(1)
            #expect(pauses == 0)
            await rig.link.close()
        }
    }

    @Test func aCloseCodeOfTheProtocolAfterTheUpgradeIsAnAuthenticationFailure() async throws {
        for (code, status) in [(4401, 401), (4403, 403)] {
            let rig = try LinkRig.make()
            rig.connector.enqueue(socket { $0.serverClose(code: code) })
            let failure = await #expect(throws: ACPRemoteLinkError.self) { try await rig.link.open() }
            #expect(failure == .authenticationFailed(.rejected(status: status)))
            #expect(rig.connector.requests.count == 1)
            await rig.link.close()
        }
    }

    @Test func aMissingOrUnusableTokenNeverReachesTheNetwork() async throws {
        let missing = try LinkRig.make(token: nil)
        let blank = try LinkRig.make(token: "   ")
        let injected = try LinkRig.make(token: "abc\r\nX-Evil: 1")
        let first = await #expect(throws: ACPRemoteLinkError.self) { try await missing.link.open() }
        let second = await #expect(throws: ACPRemoteLinkError.self) { try await blank.link.open() }
        let third = await #expect(throws: ACPRemoteLinkError.self) { try await injected.link.open() }
        #expect(first == .authenticationFailed(.missingToken))
        #expect(second == .authenticationFailed(.missingToken))
        #expect(third == .authenticationFailed(.invalidToken))
        #expect(missing.connector.requests.isEmpty && blank.connector.requests.isEmpty)
        #expect(injected.connector.requests.isEmpty)
    }

    @Test func afterAnAuthenticationFailureOpenTriesAgain() async throws {
        let rig = try LinkRig.make()
        rig.connector.enqueue(socket { $0.reject(status: 401) })
        _ = await #expect(throws: ACPRemoteLinkError.self) { try await rig.link.open() }
        _ = readyConnector(rig.connector)
        let transport = try await rig.link.open()
        await rig.states.wait { $0 == .connected }
        #expect(rig.connector.requests.count == 2)
        await transport.close()
        await rig.link.close()
    }

    @Test func aServerThatDoesNotSayHelloInTimeIsAnOutage() async throws {
        let rig = try LinkRig.make()
        let silent = FakeSocket()
        rig.connector.enqueue(silent)
        async let attempt = rig.link.open()
        await rig.sleeper.waitForSleep(7)
        await rig.sleeper.release(7)
        let down = await rig.states.wait(isReconnecting)
        #expect(down == .reconnecting(attempt: 1, retryIn: 1, reason: .noGreeting))
        #expect(Set(silent.closedWith) == [ACPRemoteCloseCode.goingAway])

        let server = readyConnector(rig.connector)
        await rig.sleeper.release(1)
        let transport = try await attempt
        #expect(server.closedWith.isEmpty)
        await transport.close()
        await rig.link.close()
    }

    @Test func aWrongGreetingIsAnOutageWithItsReason() async throws {
        let cases: [(FakeSocket, ACPRemoteFailure)] = [
            (socket { $0.push("{\"jsonrpc\":\"2.0\",\"method\":\"x\"}") }, .protocolViolation),
            (socket { $0.pushBinary() }, .protocolViolation),
            (socket { $0.push("nonsense") }, .protocolViolation),
            (socket { $0.serverClose(code: 1011) }, .closed(code: 1011)),
            (socket { $0.reject(status: 503) }, .rejected(status: 503)),
        ]
        for (socket, reason) in cases {
            let rig = try LinkRig.make()
            rig.connector.enqueue(socket)
            let waiting = Task { try await rig.link.open() }
            let down = await rig.states.wait(isReconnecting)
            #expect(down == .reconnecting(attempt: 1, retryIn: 1, reason: reason))
            waiting.cancel()
            await rig.link.close()
        }
    }

    @Test func whatRetryingCannotMendIsNotRetried() async throws {
        let cases: [(FakeSocket, ACPRemoteFailure)] = [
            (socket { $0.hello(version: 2) }, .unsupportedProtocol),
            (socket { $0.reject(status: 404) }, .rejected(status: 404)),
            (socket { $0.reject(status: 426) }, .rejected(status: 426)),
        ]
        for (socket, reason) in cases {
            let rig = try LinkRig.make()
            rig.connector.enqueue(socket)
            let failure = await #expect(throws: ACPRemoteLinkError.self) { try await rig.link.open() }
            #expect(failure == .failed(reason))
            await rig.states.wait(isFailed)
            #expect(rig.states.all.last == .failed(reason))
            #expect(rig.connector.requests.count == 1)
            // The agent was not configured, and nothing was sent to a server that does not fit.
            #expect(socket.configuration == nil)
            let pauses = await rig.sleeper.count(1)
            #expect(pauses == 0)
            await rig.link.close()
        }
    }
}

@Suite("ACP remote link: outage and reconnect")
struct ACPRemoteLinkOutageTests {
    @Test func aDroppedConnectionStaysDownUntilSomebodyAsks() async throws {
        let rig = try LinkRig.make()
        let first = readyConnector(rig.connector)
        _ = readyConnector(rig.connector)
        let one = try await rig.link.open()

        first.serverDrop()
        let down = await rig.states.wait(isDisconnected)
        #expect(down == .disconnected(.connectionLost))
        let ended = await Result { for try await _ in one.messages {} }
        #expect(throws: ACPError.self) { try ended.get() }
        // Nobody asked: no new connection, no pause, no agent started on the server.
        #expect(rig.connector.requests.count == 1)
        let pauses = await rig.sleeper.count(1)
        #expect(pauses == 0)

        let two = try await rig.link.open()
        #expect(two !== one)
        #expect(rig.connector.requests.count == 2)
        await two.close()
        await rig.link.close()
    }

    @Test func aDroppedConnectionIsOpenedAgainWhileSomebodyWaits() async throws {
        let rig = try LinkRig.make()
        let first = readyConnector(rig.connector)
        _ = readyConnector(rig.connector)
        let one = try await rig.link.open()
        let next = Task { try await rig.link.open() }
        await waitForWaiters(rig.link)

        first.serverDrop()
        let down = await rig.states.wait(isReconnecting)
        #expect(down == .reconnecting(attempt: 1, retryIn: 1, reason: .connectionLost))
        await rig.sleeper.release(1)
        let two = try await next.value
        #expect(two !== one)
        await rig.states.wait { $0 == .connected && rig.states.all.contains(.connecting(attempt: 2)) }
        await two.close()
        await rig.link.close()
    }

    @Test func thePauseDoublesUpToTheLimit() async throws {
        let rig = try LinkRig.make()
        for _ in 0..<5 { rig.connector.enqueueFailure(ACPRemoteSocketError.failed) }
        _ = readyConnector(rig.connector)
        async let transport = rig.link.open()
        for pause in [1.0, 2, 4, 8, 8] { await rig.sleeper.release(pause) }
        let open = try await transport
        await rig.states.wait { $0 == .connected }
        let pauses = rig.states.all.compactMap { state -> TimeInterval? in
            if case .reconnecting(_, let retryIn, _) = state { retryIn } else { nil }
        }
        #expect(pauses == [1, 2, 4, 8, 8])
        await open.close()
        await rig.link.close()
    }

    @Test func theSeriesContinuesAfterAShortConnectionAndRestartsAfterALongOne() async throws {
        for (lived, expected) in [(0.0, (2, 2.0)), (500.0, (1, 1.0))] {
            let clock = ClockBox()
            let rig = try LinkRig.make(now: { clock.now })
            rig.connector.enqueueFailure(ACPRemoteSocketError.failed)
            let server = readyConnector(rig.connector)
            _ = readyConnector(rig.connector)

            let first = Task { try await rig.link.open() }
            await rig.sleeper.release(1)
            _ = try await first.value
            let second = Task { try await rig.link.open() }
            await waitForWaiters(rig.link)
            clock.advance(by: lived)
            server.serverDrop()
            let down = await rig.states.wait { state in
                if case .reconnecting(let attempt, _, .connectionLost) = state { attempt == expected.0 } else { false }
            }
            #expect(down == .reconnecting(attempt: expected.0, retryIn: expected.1, reason: .connectionLost))
            second.cancel()
            await rig.link.close()
        }
    }

    @Test func aPingThatIsNotAnsweredEndsTheConnection() async throws {
        let rig = try LinkRig.make()
        let server = readyConnector(rig.connector)
        let transport = try await rig.link.open()
        await rig.sleeper.release(31)
        await rig.sleeper.waitForSleep(31)
        #expect(server.pingCount == 1)

        server.pingFails = true
        await rig.sleeper.release(31)
        let down = await rig.states.wait(isDisconnected)
        #expect(down == .disconnected(.connectionLost))
        #expect(server.closedWith == [ACPRemoteCloseCode.goingAway])
        _ = transport
        await rig.link.close()
    }

    @Test func revokingTheTokenOnAnOpenConnectionStopsTheRetries() async throws {
        let rig = try LinkRig.make()
        let server = readyConnector(rig.connector)
        _ = try await rig.link.open()
        server.serverClose(code: ACPRemoteCloseCode.unauthorized)
        await rig.states.wait(isAuthFailure)
        #expect(rig.states.all.last == .authenticationFailed(.rejected(status: 401)))
        let pauses = await rig.sleeper.count(1)
        #expect(pauses == 0)
        #expect(rig.connector.requests.count == 1)
        await rig.link.close()
    }

    @Test func closingTheTransportLeavesTheLinkIdleWithoutReconnecting() async throws {
        let rig = try LinkRig.make()
        _ = readyConnector(rig.connector)
        let first = try await rig.link.open()
        await first.close()
        await rig.states.wait { $0 == .idle && rig.states.all.count > 1 }
        let pauses = await rig.sleeper.count(1)
        #expect(pauses == 0)
        #expect(rig.connector.requests.count == 1)

        _ = readyConnector(rig.connector)
        let second = try await rig.link.open()
        #expect(second !== first)
        #expect(rig.connector.requests.count == 2)
        await second.close()
        await rig.link.close()
    }

    @Test func openRightAfterClosingTheTransportGetsAConnection() async throws {
        let rig = try LinkRig.make()
        _ = readyConnector(rig.connector)
        var transport = try await rig.link.open()
        for _ in 0..<25 {
            _ = readyConnector(rig.connector)
            await transport.close()
            // No pause between the two: the link may not have noticed the end yet.
            transport = try await rig.link.open()
        }
        #expect(rig.connector.requests.count == 26)
        await rig.link.close()
    }

    @Test func aConnectionNobodyWaitsForAnyMoreIsClosed() async throws {
        let rig = try LinkRig.make()
        let server = FakeSocket()
        server.hello()
        rig.connector.enqueue { _ in
            await Task.yield()
            return server
        }
        let waiting = Task { try await rig.link.open() }
        await waitForWaiters(rig.link)
        waiting.cancel()
        _ = await waiting.result
        await rig.states.wait { $0 == .idle && rig.states.all.count > 1 }
        await rig.link.close()
        #expect(rig.connector.requests.count <= 1)
    }

    @Test func closingTheLinkEndsEverything() async throws {
        let rig = try LinkRig.make()
        let server = readyConnector(rig.connector)
        let transport = try await rig.link.open()
        await rig.link.close()
        await rig.states.wait { $0 == .ended }
        #expect(server.closedWith == [ACPRemoteCloseCode.normal])
        let end = await transport.waitUntilEnded()
        #expect(end == .closedLocally)
        let failure = await #expect(throws: ACPRemoteLinkError.self) { try await rig.link.open() }
        #expect(failure == .ended)
    }

    @Test func aCancelledOpenStopsTheAttempts() async throws {
        let rig = try LinkRig.make()
        rig.connector.enqueueFailure(ACPRemoteSocketError.failed)
        let waiting = Task { try await rig.link.open() }
        await rig.states.wait(isReconnecting)
        waiting.cancel()
        let outcome = await waiting.result
        #expect(throws: CancellationError.self) { try outcome.get() }
        await rig.states.wait { $0 == .idle && rig.states.all.count > 1 }
        #expect(rig.connector.requests.count == 1)
        await rig.link.close()
    }
}

final class ClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 0
    var now: Date { lock.withLock { Date(timeIntervalSince1970: seconds) } }
    func advance(by delta: TimeInterval) { lock.withLock { seconds += delta } }
}

extension Result where Failure == any Error {
    init(_ body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
