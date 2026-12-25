import Foundation
import Testing

@testable import SyncKit

/// A rename of only letter case that both sides have made and the state has not recorded: the answer of the server
/// was lost, or the app ended before the state was saved.
@Suite struct SyncCaseRenameRecoveryTests {
    private let server = InMemoryRemoteServer()
    private let clock = TestClock()

    private func device(_ name: String) -> TestDevice { TestDevice(name, server: server, clock: clock) }

    private func rename(_ device: TestDevice, _ old: String, to new: String) async {
        let text = await device.local.text(old) ?? ""
        await device.local.remove(old)
        await device.edit(new, text)
    }

    @Test(arguments: [false, true]) func aLostAnswerOfTheMoveIsRecovered(completeListings: Bool) async throws {
        await server.setListsCompletely(completeListings)
        let mac = device("Mac")
        await mac.local.put("note.md", "one\n")
        try await mac.sync()

        await rename(mac, "note.md", to: "Note.md")
        mac.hooks.setFault { operation, _ in operation == "move" ? .networkAfter : nil }
        await #expect(throws: (any Error).self) { try await mac.sync() }
        mac.hooks.setFault(nil)
        #expect(await server.paths() == ["Note.md"])

        await mac.edit("Note.md", "one\ntwo\n")
        let report = try await mac.sync()
        #expect(report.collisions == [])
        #expect(report.conflicts == [])
        #expect(await server.text("Note.md") == "one\ntwo\n")
        #expect(await mac.local.paths() == ["Note.md"])
    }

    @Test func aRenameAppliedHereButNotRecordedStillReceivesEdits() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.local.put("note.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        await rename(mac, "note.md", to: "Note.md")
        try await mac.sync()

        let before = try #require(await phone.storage.loadState())
        try await phone.sync()
        await phone.storage.saveState(before)

        await mac.edit("Note.md", "one\ntwo\n")
        try await mac.sync()
        let report = try await phone.sync()
        #expect(report.collisions == [])
        #expect(report.conflicts == [])
        #expect(await phone.local.text("Note.md") == "one\ntwo\n")
    }

    /// The state a stuck device has: the old name in the record, the new one on both sides, with edits since.
    @Test func aDeviceThatIsAlreadyStuckRecovers() async throws {
        let mac = device("Mac")
        await mac.local.put("note.md", "one\n")
        try await mac.sync()
        let stuck = try #require(await mac.storage.loadState())
        await rename(mac, "note.md", to: "Note.md")
        try await mac.sync()
        await mac.storage.saveState(stuck)
        await server.put("Note.md", "one\nfrom elsewhere\n")

        let report = try await mac.sync()
        #expect(report.collisions == [])
        #expect(await mac.local.text("Note.md") == "one\nfrom elsewhere\n")
        #expect(try #require(await mac.storage.loadState()).entries.keys.sorted() == ["Note.md"])
    }

    /// Stuck and deleted here meanwhile: nothing is deleted on the server because of an old record, the note comes
    /// back and can be deleted again.
    @Test func aStuckDeviceThatDeletedTheNoteGetsItBack() async throws {
        let mac = device("Mac")
        await mac.local.put("note.md", "one\n")
        try await mac.sync()
        let stuck = try #require(await mac.storage.loadState())
        await rename(mac, "note.md", to: "Note.md")
        try await mac.sync()
        await mac.storage.saveState(stuck)
        await mac.local.remove("Note.md")

        try await mac.sync()
        #expect(await mac.local.text("Note.md") == "one\n")
        #expect(await server.paths() == ["Note.md"])
    }

    @Test func twoRealFilesThatDifferInCaseStayReported() async throws {
        let mac = device("Mac")
        await mac.local.put("note.md", "one\n")
        try await mac.sync()
        await server.put("Note.md", "other\n")

        let report = try await mac.sync()
        #expect(report.collisions == [["Note.md", "note.md"]])
        #expect(await server.paths() == ["Note.md", "note.md"])
        #expect(await mac.local.paths() == ["note.md"])
    }
}
