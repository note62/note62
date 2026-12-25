import Foundation
import Testing

@testable import SyncKit

/// A complete listing without any file while the device tracks some: an unmounted disk or a wrong folder on the
/// server looks exactly like that, so the run asks whatever the number of files.
@Suite struct SyncEmptyListingTests {
    private let server = InMemoryRemoteServer()
    private let clock = TestClock()

    private func emptyServer() async {
        await server.setListsCompletely(true)
        for path in await server.paths() { await server.remove(path) }
    }

    private func expectQuestion(_ device: TestDevice, keeping count: Int) async {
        let error = await #expect(throws: SyncError.self) { try await device.sync() }
        guard case .suspiciousRemoteDeletion(let missing, let known) = error else {
            Issue.record("another error: \(String(describing: error))")
            return
        }
        #expect(missing == known)
        #expect(await device.local.paths().count == count)
    }

    @Test(arguments: [1, 9]) func anEmptyListingAsks(files: Int) async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        for index in 1...files { await mac.local.put("note\(index).md", "text \(index)\n") }
        try await mac.sync()

        await emptyServer()
        await expectQuestion(mac, keeping: files)
    }

    @Test func anEmptyListingAsksAfterAnInterruptedFirstDownload() async throws {
        for index in 1...3 { await server.put("note\(index).md", "\(index)\n") }
        let mac = TestDevice("Mac", server: server, clock: clock)
        mac.hooks.setFault { operation, path in operation == "read" && path == "note3.md" ? .networkBefore : nil }
        await #expect(throws: (any Error).self) { try await mac.sync() }
        mac.hooks.setFault(nil)

        await emptyServer()
        await expectQuestion(mac, keeping: 2)
    }

    @Test func anEmptyListingOfAnEncryptedVaultAsks() async throws {
        let created = try await createVault(on: server)
        let mac = TestDevice("Mac", clock: clock, encrypted: created.adapter)
        let ofTheVault = Set(await server.paths())
        await mac.local.put("note.md", "text\n")
        try await mac.sync()

        await server.setListsCompletely(true)
        for path in await server.paths() where !ofTheVault.contains(path) { await server.remove(path) }
        await expectQuestion(mac, keeping: 1)
    }

    @Test func theAnswerThatTheDeletionIsRightDeletes() async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        await mac.local.put("note.md", "text\n")
        try await mac.sync()
        await emptyServer()

        let report = try await mac.confirmingDeletion(on: server)
        #expect(report.deletedLocal == ["note.md"])
        #expect(await mac.local.paths() == [])
    }

    @Test func oneDeletionBesideAnotherFileIsNotAsked() async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        await mac.local.put("a.md", "a\n")
        await mac.local.put("b.md", "b\n")
        try await mac.sync()

        await server.setListsCompletely(true)
        await server.remove("a.md")
        #expect(try await mac.sync().deletedLocal == ["a.md"])
    }
}

extension TestDevice {
    /// The run after the user answered that the deletion is right.
    func confirmingDeletion(on server: InMemoryRemoteServer) async throws -> SyncReport {
        clock.advance(by: 10)
        let engine = SyncEngine(
            local: local, adapter: InMemorySyncAdapter(server: server), storage: storage,
            options: SyncOptions(deviceName: name, allowMassRemoteDeletion: true), clock: { [clock] in clock.now })
        return try await engine.sync()
    }
}
