import Foundation
import Testing

@testable import AgentKit

/// A switch the tests flip, read by a script or a clock of the link.
private final class RaceSwitch: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    private var action: (@Sendable () -> Void)?

    var isOn: Bool { lock.withLock { on } }
    func turnOn() { lock.withLock { on = true } }

    /// `fire()` runs the action once.
    func arm(_ action: @escaping @Sendable () -> Void) { lock.withLock { self.action = action } }
    func fire() {
        let run = lock.withLock { () -> (@Sendable () -> Void)? in
            defer { action = nil }
            return action
        }
        run?()
    }
}

private func readySocket() -> FakeSocket {
    let socket = FakeSocket()
    socket.hello()
    return socket
}

@Suite("ACP remote link: races")
struct ACPRemoteLinkRaceTests {
    // The caller of `open()` is cancelled at the very moment the transport is handed over: it never sees the
    // transport, so the link has to close it, or the next `open()` would wait for it for ever.
    @Test func aCallerCancelledAtTheHandoverDoesNotBlockTheNextOpen() async throws {
        let flag = RaceSwitch()
        let rig = try LinkRig.make(now: {
            flag.fire()
            return Date(timeIntervalSince1970: 0)
        })
        let first = readySocket()
        let second = readySocket()
        rig.connector.enqueue { _ in
            while !flag.isOn { await Task.yield() }
            return first
        }
        rig.connector.enqueue(second)

        let link = rig.link
        let caller = Task<Bool, Never> {
            do {
                _ = try await link.open()
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        // `now()` runs right after the transport was handed over, before the caller continues.
        flag.arm { caller.cancel() }
        flag.turnOn()
        let cancelled = await caller.value
        #expect(cancelled)
        while first.closedWith.isEmpty { await Task.yield() }

        let transport = try await link.open()
        #expect(rig.connector.requests.count == 2)
        await transport.close()
        await link.close()
    }

    // A runner that was abandoned and comes back from its dial late must not touch the state of the new one.
    @Test func anAbandonedRunnerDoesNotDisturbTheNewOne() async throws {
        let rig = try LinkRig.make()
        let gate = RaceSwitch()
        let late = readySocket()
        let current = readySocket()
        rig.connector.enqueue { _ in
            while !gate.isOn { await Task.yield() }
            return late
        }
        rig.connector.enqueue(current)

        let link = rig.link
        let abandoned = Task { try await link.open() }
        await waitFor { await link.waiting == 1 }
        abandoned.cancel()
        await waitFor { await link.waiting == 0 }

        let transport = try await link.open()
        await rig.states.wait { $0 == .connected }
        gate.turnOn()
        // The old runner returns from its dial, finds it is out of date and closes what it got.
        while late.closedWith.isEmpty { await Task.yield() }

        #expect(await link.state == .connected)
        let third = Task { try await link.open() }
        await waitFor { await link.waiting == 1 }
        #expect(rig.connector.requests.count == 2)
        third.cancel()
        await transport.close()
        await link.close()
    }

    // A task that is cancelled before it calls `open()` starts no runner: nothing connects for nobody.
    @Test func aCallerCancelledBeforeOpenStartsNoConnection() async throws {
        let rig = try LinkRig.make()
        let link = rig.link
        let caller = Task<Bool, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await link.open()
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        let cancelled = await caller.value
        #expect(cancelled)
        for _ in 0..<50 { await Task.yield() }
        #expect(rig.connector.requests.isEmpty)
        #expect(await link.state == .idle)
        let pauses = await rig.sleeper.count(1)
        #expect(pauses == 0)
        await link.close()
    }
}

private func waitFor(_ condition: () async -> Bool) async {
    while !(await condition()) { await Task.yield() }
}
