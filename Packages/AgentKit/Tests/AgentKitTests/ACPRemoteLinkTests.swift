import Foundation
import Testing

@testable import AgentKit

private func isReconnecting(_ state: ACPRemoteState) -> Bool {
    if case .reconnecting = state { true } else { false }
}

private func isAuthFailure(_ state: ACPRemoteState) -> Bool {
    if case .authenticationFailed = state { true } else { false }
}

private func readyConnector(_ connector: FakeConnector) -> FakeSocket {
    let socket = FakeSocket()
    socket.hello()
    connector.enqueue(socket)
    return socket
}

@Suite("ACP remote link: connecting")
struct ACPRemoteLinkConnectTests {
    @Test func connectsWithTheTokenInTheHeaderAndReportsTheStates() async throws {
        let rig = try LinkRig.make(agent: "claude")
        _ = readyConnector(rig.connector)
        let transport = try await rig.link.open()
        await rig.states.wait { $0 == .connected }

        let seen = rig.states.all
        #expect(seen == [.idle, .connecting(attempt: 1), .connected])
        let request = try #require(rig.connector.requests.first)
        #expect(request.headers["Authorization"] == "Bearer \(remoteToken)")
        #expect(request.headers["X-Note62-Agent"] == "claude")
        #expect(!request.url.absoluteString.contains(remoteToken))
        #expect(rig.connector.maxMessageBytes == [ACPRemoteOptions().maxMessageBytes])
        await transport.close()
        await rig.link.close()
    }

    @Test func aRefusedUpgradeIsAnAuthenticationFailureAndIsNotRepeated() async throws {
        for status in [401, 403] {
            let rig = try LinkRig.make()
            rig.connector.enqueue { _ in
                let socket = FakeSocket()
                socket.reject(status: status)
                return socket
            }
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
            let socket = FakeSocket()
            socket.serverClose(code: code)
            rig.connector.enqueue(socket)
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
        rig.connector.enqueue { _ in
            let socket = FakeSocket()
            socket.reject(status: 401)
            return socket
        }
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
        await rig.sleeper.release(7)
        let down = await rig.states.wait(isReconnecting)
        #expect(down == .reconnecting(attempt: 1, retryIn: 1, reason: .noGreeting))
        #expect(Set(silent.closedWith) == [ACPRemoteCloseCode.goingAway])

        let socket = readyConnector(rig.connector)
        await rig.sleeper.release(1)
        let transport = try await attempt
        #expect(socket.closedWith.isEmpty)
        await transport.close()
        await rig.link.close()
    }

    @Test func aWrongGreetingIsAnOutageWithItsReason() async throws {
        let cases: [(FakeSocket, ACPRemoteFailure)] = [
            (
                {
                    let s = FakeSocket(); s.push("{\"jsonrpc\":\"2.0\",\"method\":\"x\"}"); return s
                }(), .protocolViolation
            ),
            (
                {
                    let s = FakeSocket(); s.pushBinary(); return s
                }(), .protocolViolation
            ),
            (
                {
                    let s = FakeSocket(); s.push("nonsense"); return s
                }(), .protocolViolation
            ),
            (
                {
                    let s = FakeSocket(); s.hello(version: 2); return s
                }(), .unsupportedProtocol
            ),
            (
                {
                    let s = FakeSocket(); s.serverClose(code: 1011); return s
                }(), .closed(code: 1011)
            ),
            (
                {
                    let s = FakeSocket(); s.reject(status: 404); return s
                }(), .rejected(status: 404)
            ),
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
}

@Suite("ACP remote link: outage and reconnect")
struct ACPRemoteLinkOutageTests {
    @Test func aDroppedConnectionIsOpenedAgainAfterAPause() async throws {
        let rig = try LinkRig.make()
        let first = readyConnector(rig.connector)
        let second = readyConnector(rig.connector)
        let one = try await rig.link.open()

        first.serverDrop()
        let down = await rig.states.wait(isReconnecting)
        #expect(down == .reconnecting(attempt: 1, retryIn: 1, reason: .connectionLost))
        let ended = await Result { for try await _ in one.messages {} }
        #expect(throws: ACPError.self) { try ended.get() }

        async let next = rig.link.open()
        await rig.sleeper.release(1)
        let two = try await next
        #expect(two !== one)
        #expect(rig.connector.requests.count == 2)
        #expect(second.closedWith.isEmpty)
        await rig.states.wait { $0 == .connected }
        #expect(
            rig.states.all.suffix(3) == [
                .reconnecting(attempt: 1, retryIn: 1, reason: .connectionLost), .connecting(attempt: 2), .connected,
            ])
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
        let reasons = rig.states.all.compactMap { state -> TimeInterval? in
            if case .reconnecting(_, let retryIn, _) = state { retryIn } else { nil }
        }
        #expect(reasons == [1, 2, 4, 8, 8])
        await open.close()
        await rig.link.close()
    }

    @Test func theSeriesRestartsOnlyAfterAConnectionThatLived() async throws {
        let clock = ClockBox()
        let rig = try LinkRig.make(now: { clock.now })
        rig.connector.enqueueFailure(ACPRemoteSocketError.failed)
        let shortLived = readyConnector(rig.connector)
        let longLived = readyConnector(rig.connector)
        _ = readyConnector(rig.connector)

        let first = Task { try await rig.link.open() }
        await rig.sleeper.release(1)
        let a = try await first.value
        shortLived.serverDrop()  // dropped at once: still the second failure in a row
        await rig.states.wait { $0 == .reconnecting(attempt: 2, retryIn: 2, reason: .connectionLost) }
        async let second = rig.link.open()
        await rig.sleeper.release(2)
        let b = try await second

        clock.advance(by: 500)
        longLived.serverDrop()  // after a long connection the series starts again
        await rig.states.wait { $0 == .reconnecting(attempt: 1, retryIn: 1, reason: .connectionLost) }
        #expect(a !== b)
        await rig.link.close()
    }

    @Test func aPingThatIsNotAnsweredEndsTheConnection() async throws {
        let rig = try LinkRig.make()
        let socket = readyConnector(rig.connector)
        let transport = try await rig.link.open()
        await rig.sleeper.release(31)
        await rig.sleeper.waitForSleep(31)
        #expect(socket.pingCount == 1)

        socket.pingFails = true
        await rig.sleeper.release(31)
        let down = await rig.states.wait(isReconnecting)
        #expect(down == .reconnecting(attempt: 1, retryIn: 1, reason: .connectionLost))
        #expect(socket.closedWith == [ACPRemoteCloseCode.goingAway])
        _ = transport
        await rig.link.close()
    }

    @Test func revokingTheTokenOnAnOpenConnectionStopsTheRetries() async throws {
        let rig = try LinkRig.make()
        let socket = readyConnector(rig.connector)
        _ = try await rig.link.open()
        socket.serverClose(code: ACPRemoteCloseCode.unauthorized)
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

        _ = readyConnector(rig.connector)
        let second = try await rig.link.open()
        #expect(second !== first)
        #expect(rig.connector.requests.count == 2)
        await second.close()
        await rig.link.close()
    }

    @Test func aConnectionThatCameWhileNobodyWaitedIsHandedOverByOpen() async throws {
        let rig = try LinkRig.make()
        let first = readyConnector(rig.connector)
        let one = try await rig.link.open()
        _ = readyConnector(rig.connector)
        first.serverDrop()
        await rig.states.wait(isReconnecting)
        await rig.sleeper.release(1)
        await rig.states.wait { $0 == .connected && rig.states.all.filter { $0 == .connected }.count == 2 }
        let two = try await rig.link.open()
        #expect(two !== one)
        #expect(rig.connector.requests.count == 2)
        await rig.link.close()
    }

    @Test func closingTheLinkEndsEverything() async throws {
        let rig = try LinkRig.make()
        let socket = readyConnector(rig.connector)
        let transport = try await rig.link.open()
        await rig.link.close()
        await rig.states.wait { $0 == .ended }
        #expect(socket.closedWith == [ACPRemoteCloseCode.normal])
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
