import Foundation
import Testing
import VaultKit

@testable import SyncKit

@Suite struct SyncEngineTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    private func device(
        _ name: String, capabilities: SyncCapabilities = .full, options: ((inout SyncOptions) -> Void)? = nil
    ) -> TestDevice {
        TestDevice(name, server: server, clock: clock, capabilities: capabilities, options: options)
    }

    // MARK: Basic flow

    @Test func newFilesGoToTheServerAndToTheOtherDevice() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("Notes/a.md", "hello\n")
        await mac.edit("pic.bin", "binary")
        let first = try await mac.sync()
        #expect(first.uploaded.sorted() == ["Notes/a.md", "pic.bin"])
        #expect(await server.text("Notes/a.md") == "hello\n")

        let second = try await phone.sync()
        #expect(second.downloaded.sorted() == ["Notes/a.md", "pic.bin"])
        #expect(await phone.local.text("Notes/a.md") == "hello\n")

        let quiet = try await mac.sync()
        #expect(quiet.madeNoChanges)
        #expect(try await phone.sync().madeNoChanges)
    }

    @Test func changesPropagateBothWays() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("a.md", "one\n")
        try await mac.sync()
        try await phone.sync()
        await phone.edit("a.md", "one\ntwo\n")
        let up = try await phone.sync()
        #expect(up.uploaded == ["a.md"])
        let down = try await mac.sync()
        #expect(down.downloaded == ["a.md"])
        #expect(await mac.local.text("a.md") == "one\ntwo\n")
        // The replaced local version went to the history.
        let records = await mac.history.records
        #expect(records.map(\.data) == [Data("one\n".utf8)])
    }

    @Test func remoteDeletionMovesTheLocalFileToTheTrash() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("a.md", "keep me\n")
        await mac.edit("stays.md", "stays\n")
        try await mac.sync()
        try await phone.sync()
        await mac.local.remove("a.md")
        let deleted = try await mac.sync()
        #expect(deleted.deletedRemote == ["a.md"])
        let result = try await phone.sync()
        #expect(result.deletedLocal == ["a.md"])
        #expect(await phone.local.paths() == ["stays.md"])
        let trashed = await phone.local.trashed
        #expect(trashed.map(\.path) == ["a.md"])
        #expect(trashed.first?.data == Data("keep me\n".utf8))
        #expect(await phone.history.records.contains { $0.reason == .deletedByRemote })
    }

    @Test func changeBeatsDeletion() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("a.md", "v1\n")
        await mac.edit("b.md", "v1\n")
        try await mac.sync()
        try await phone.sync()
        // Phone deletes a, Mac edits a; Mac deletes b, Phone edits b.
        await phone.local.remove("a.md")
        await mac.edit("a.md", "v2\n")
        await mac.local.remove("b.md")
        await phone.edit("b.md", "v2\n")
        try await mac.sync()
        try await phone.sync()
        try await mac.sync()
        #expect(await server.text("a.md") == "v2\n")
        #expect(await server.text("b.md") == "v2\n")
        #expect(await phone.local.text("a.md") == "v2\n")
        #expect(await mac.local.text("b.md") == "v2\n")
    }

    @Test func sameContentOnBothSidesNeedsNoConflict() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("a.md", "same\n")
        await phone.edit("a.md", "same\n")
        try await mac.sync()
        let report = try await phone.sync()
        #expect(report.conflicts.isEmpty)
        #expect(report.downloaded.isEmpty)
        #expect(await server.paths() == ["a.md"])
    }

    // MARK: Conflicts

    @Test func nonOverlappingTextChangesAreMerged() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        let base = "title\n\nline 1\nline 2\nline 3\nline 4\nline 5\n"
        await mac.edit("a.md", base)
        try await mac.sync()
        try await phone.sync()
        await mac.edit("a.md", base.replacingOccurrences(of: "title", with: "TITLE"))
        await phone.edit("a.md", base + "line 6\n")
        try await mac.sync()
        let report = try await phone.sync()
        #expect(report.merged == ["a.md"])
        #expect(report.conflicts.isEmpty)
        let expected = "TITLE\n\nline 1\nline 2\nline 3\nline 4\nline 5\nline 6\n"
        #expect(await phone.local.text("a.md") == expected)
        #expect(await server.text("a.md") == expected)
        try await mac.sync()
        #expect(await mac.local.text("a.md") == expected)
        #expect(await server.paths() == ["a.md"])
    }

    @Test func overlappingTextChangesKeepLocalAndSaveTheRemoteAsCopy() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("Notes/a.md", "a\nb\nc\n")
        try await mac.sync()
        try await phone.sync()
        await mac.edit("Notes/a.md", "a\nMAC\nc\n")
        await phone.edit("Notes/a.md", "a\nPHONE\nc\n")
        try await mac.sync()
        let report = try await phone.sync()
        #expect(report.conflicts.count == 1)
        let copy = try #require(report.conflicts.first?.copyPath)
        #expect(copy.hasPrefix("Notes/a (conflict Phone 2027-"))
        #expect(copy.hasSuffix(").md"))
        #expect(await phone.local.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await phone.local.text(copy) == "a\nMAC\nc\n")
        // Both versions are on the server, and the Mac gets the conflict copy too.
        #expect(await server.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await server.text(copy) == "a\nMAC\nc\n")
        try await mac.sync()
        #expect(await mac.local.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await mac.local.text(copy) == "a\nMAC\nc\n")
    }

    @Test func nonTextFilesAlwaysGetACopy() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("scan.pdf", "v1")
        try await mac.sync()
        try await phone.sync()
        await mac.edit("scan.pdf", "mac")
        await phone.edit("scan.pdf", "phone")
        try await mac.sync()
        let report = try await phone.sync()
        let copy = try #require(report.conflicts.first?.copyPath)
        #expect(copy.hasPrefix("scan (conflict Phone "))
        #expect(copy.hasSuffix(").pdf"))
        #expect(await phone.local.text(copy) == "mac")
        #expect(await phone.local.text("scan.pdf") == "phone")
    }

    @Test func createdOnBothSidesWithDifferentContentGivesACopy() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("new.md", "from mac\n")
        await phone.edit("new.md", "from phone\n")
        try await mac.sync()
        let report = try await phone.sync()
        #expect(report.conflicts.count == 1)
        #expect(await phone.local.text("new.md") == "from phone\n")
        #expect(await phone.local.text(report.conflicts[0].copyPath) == "from mac\n")
    }

    // MARK: Moves

    @Test func localRenameIsAMoveOnTheServer() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("old.md", "content that is moved\n")
        try await mac.sync()
        try await phone.sync()
        let version = await server.version("old.md")
        let data = try #require(await mac.local.data("old.md"))
        await mac.local.remove("old.md")
        await mac.edit("Folder/new.md", (String(bytes: data, encoding: .utf8) ?? ""))
        let report = try await mac.sync()
        #expect(report.moved == [.init(from: "old.md", to: "Folder/new.md", wasUploaded: true)])
        #expect(report.uploaded.isEmpty)
        #expect(await server.paths() == ["Folder/new.md"])
        #expect(await server.version("Folder/new.md") == version)  // the content was not uploaded again

        try await phone.sync()
        #expect(await phone.local.paths() == ["Folder/new.md"])
        #expect(try await mac.sync().madeNoChanges)
    }

    @Test func remoteMoveWithKnownHashIsALocalMove() async throws {
        let mac = device("Mac", capabilities: [.conditionalWrite, .contentHash])
        let phone = device("Phone", capabilities: [.conditionalWrite, .contentHash])
        await mac.edit("old.md", "content that is moved\n")
        try await mac.sync()
        try await phone.sync()
        await mac.local.remove("old.md")
        await mac.edit("new.md", "content that is moved\n")
        try await mac.sync()
        let report = try await phone.sync()
        #expect(report.moved == [.init(from: "old.md", to: "new.md")])
        #expect(report.downloaded.isEmpty)
        #expect(await phone.local.paths() == ["new.md"])
        #expect(await phone.local.trashed.isEmpty)
    }

    @Test func movedFileThatWasChangedMeanwhileFallsBackToCreateAndDelete() async throws {
        let mac = device("Mac")
        await mac.edit("old.md", "content\n")
        try await mac.sync()
        // Somebody edits the file remotely; the local rename is no longer a pure move.
        await server.put("old.md", "changed remotely\n")
        await mac.local.remove("old.md")
        await mac.edit("new.md", "content\n")
        let report = try await mac.sync()
        #expect(report.moved.isEmpty)
        #expect(await server.text("new.md") == "content\n")
        #expect(await server.text("old.md") == "changed remotely\n")  // change beats deletion
    }

    // MARK: Failures

    @Test func lostAnswerOfAWriteIsRecognizedByContentOnTheNextRun() async throws {
        let mac = device("Mac")
        await mac.edit("a.md", "data\n")
        mac.hooks.setFault { operation, _ in operation == "write" ? .networkAfter : nil }
        await #expect(throws: SyncAdapterError.self) { try await mac.sync() }
        #expect(await server.text("a.md") == "data\n")
        mac.hooks.setFault(nil)
        let report = try await mac.sync()
        #expect(report.conflicts.isEmpty)
        #expect(report.uploaded.isEmpty)
        #expect(await server.paths() == ["a.md"])
        #expect(try await mac.sync().madeNoChanges)
    }

    @Test func interruptedDownloadLeavesNoHalfFile() async throws {
        let mac = device("Mac")
        let phone = device("Phone")
        await mac.edit("a.md", "a\n")
        await mac.edit("b.md", "b\n")
        try await mac.sync()
        phone.hooks.setFault { operation, path in operation == "read" && path == "b.md" ? .networkBefore : nil }
        await #expect(throws: SyncAdapterError.self) { try await phone.sync() }
        #expect(await phone.local.paths() == ["a.md"])
        phone.hooks.setFault(nil)
        let report = try await phone.sync()
        #expect(report.downloaded == ["b.md"])
    }

    @Test func failedConditionSendsThePathThroughTheDecisionAgain() async throws {
        let mac = device("Mac")
        await mac.edit("a.md", "1\n2\n3\n4\n5\n")
        try await mac.sync()
        await mac.edit("a.md", "ONE\n2\n3\n4\n5\n")
        // Between listing and write another client changes the end of the file.
        let once = OnceFlag()
        mac.hooks.setInterleave { [server] operation, path in
            if operation == "write", path == "a.md", once.take() { await server.put("a.md", "1\n2\n3\n4\nFIVE\n") }
        }
        let report = try await mac.sync()
        #expect(report.merged == ["a.md"])
        #expect(await server.text("a.md") == "ONE\n2\n3\n4\nFIVE\n")
        #expect(await mac.local.text("a.md") == "ONE\n2\n3\n4\nFIVE\n")
    }

    @Test func serverWithoutConditionsIsCheckedBeforeOverwriting() async throws {
        let mac = device("Mac", capabilities: [])
        await mac.edit("a.md", "mine\n")
        try await mac.sync()
        await mac.edit("a.md", "mine 2\n")
        let once = OnceFlag()
        mac.hooks.setInterleave { [server] operation, path in
            if operation == "stat", path == "a.md", once.take() { await server.put("a.md", "theirs\n") }
        }
        let report = try await mac.sync()
        // The remote change was noticed before the write, so nothing was overwritten blindly.
        #expect(report.conflicts.count == 1)
        let copy = report.conflicts[0].copyPath
        #expect(await mac.local.text(copy) == "theirs\n")
    }

    @Test func authenticationErrorStopsTheRunAndKeepsTheProgress() async throws {
        let mac = device("Mac")
        await mac.edit("a.md", "a\n")
        await mac.edit("b.md", "b\n")
        mac.hooks.setFault { _, path in path == "b.md" ? .networkBefore : nil }
        await #expect(throws: SyncAdapterError.network("injected: write b.md")) { try await mac.sync() }
        #expect(await server.paths() == ["a.md"])
        let state = try #require(await mac.storage.state)
        #expect(state.entries.keys.sorted() == ["a.md"])
    }

    // MARK: Listing modes and state

    @Test func changeTokenListingTransfersOnlyChanges() async throws {
        let caps: SyncCapabilities = [.conditionalWrite, .changeToken]
        let mac = device("Mac", capabilities: caps)
        let phone = device("Phone", capabilities: caps)
        await mac.edit("a.md", "a\n")
        await mac.edit("b.md", "b\n")
        try await mac.sync()
        try await phone.sync()
        #expect(await phone.storage.state?.remoteToken != nil)
        await mac.edit("a.md", "a2\n")
        await mac.local.remove("b.md")
        try await mac.sync()
        let report = try await phone.sync()
        #expect(report.downloaded == ["a.md"])
        #expect(report.deletedLocal == ["b.md"])
        #expect(try await phone.sync().madeNoChanges)
    }

    @Test func resetStateComparesByContentAndLosesNothing() async throws {
        let mac = device("Mac")
        await mac.edit("same.md", "same\n")
        await mac.edit("differs.md", "mac\n")
        try await mac.sync()
        await server.put("differs.md", "server\n")
        // A fresh device with the same local files (state deleted).
        let fresh = device("Mac")
        await fresh.edit("same.md", "same\n")
        await fresh.edit("differs.md", "mac\n")
        let report = try await fresh.sync()
        #expect(report.conflicts.count == 1)
        #expect(await fresh.local.text("differs.md") == "mac\n")
        #expect(await fresh.local.text(report.conflicts[0].copyPath) == "server\n")
        #expect(report.downloaded.isEmpty)
    }

    @Test func otherRemoteResetsTheState() async throws {
        let mac = device("Mac")
        await mac.edit("a.md", "a\n")
        try await mac.sync()
        let other = InMemoryRemoteServer()
        let moved = SyncEngine(
            local: mac.local, adapter: InMemorySyncAdapter(server: other, identifier: "memory://other"),
            storage: mac.storage, options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        let report = try await moved.sync()
        #expect(report.stateWasReset)
        #expect(report.uploaded == ["a.md"])
    }

    @Test func newerStateFormatIsRefused() async throws {
        let mac = device("Mac")
        await mac.storage.saveState(SyncState(formatVersion: SyncState.currentFormatVersion + 1))
        await #expect(throws: SyncError.unsupportedStateVersion(SyncState.currentFormatVersion + 1)) {
            try await mac.sync()
        }
    }

    @Test func listingThatLacksMostFilesIsNotTrusted() async throws {
        let mac = device("Mac")
        for index in 0..<12 { await mac.edit("n\(index).md", "note \(index)\n") }
        try await mac.sync()
        for index in 0..<12 { await server.remove("n\(index).md") }
        await #expect(throws: SyncError.suspiciousRemoteDeletion(missing: 12, known: 12)) { try await mac.sync() }
        #expect(await mac.local.paths().count == 12)
        // After the user confirms, the files are moved to the trash, not destroyed.
        let confirmed = SyncEngine(
            local: mac.local, adapter: InMemorySyncAdapter(server: server), storage: mac.storage,
            options: SyncOptions(deviceName: "Mac", allowMassRemoteDeletion: true), clock: { [clock] in clock.now })
        let report = try await confirmed.sync()
        #expect(report.deletedLocal.count == 12)
        #expect(await mac.local.trashed.count == 12)
    }

    @Test func excludedAndOversizedFilesAreNotSynchronized() async throws {
        let mac = device("Mac") { $0.maximumFileSize = 10 }
        await mac.edit(".note62/workspace-mac.json", "{}")
        await mac.edit(".DS_Store", "x")
        await mac.edit(".git/config", "x")
        await mac.edit("big.bin", "0123456789ABCDEF")
        await mac.edit("ok.md", "ok\n")
        let report = try await mac.sync()
        #expect(report.uploaded == ["ok.md"])
        #expect(report.skipped == ["big.bin"])
        #expect(await server.paths() == ["ok.md"])
    }

    @Test func conflictCopyNameFormat() async {
        let mac = device("Mac/Book")
        let name = await mac.engine.conflictCopyName(for: "Notes/Poznámka.md", counter: 1)
        #expect(name.hasPrefix("Notes/Poznámka (conflict Mac-Book "))
        #expect(name.hasSuffix(").md"))
        let second = await mac.engine.conflictCopyName(for: ".hidden", counter: 2)
        #expect(second.hasPrefix(".hidden (conflict Mac-Book "))
        #expect(second.hasSuffix(" 2)"))
    }

    @Test(arguments: [
        (TextLanguage.czech, "konflikt"), (.english, "conflict"), (.german, "conflict"), (.spanish, "conflict"),
        (.french, "conflict"),
    ])
    func theWordInTheNameOfACopyFollowsTheLanguage(language: TextLanguage, word: String) async {
        let mac = device("Mac") { $0.language = language }
        let name = await mac.engine.conflictCopyName(for: "a.md", counter: 1)
        #expect(name.hasPrefix("a (\(word) Mac "))
    }
}

final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if used { return false }
        used = true
        return true
    }
}
