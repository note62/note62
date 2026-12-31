import Foundation
import Testing
import VaultKit

@testable import SyncKit

@Suite struct ConflictTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    /// Phone and Mac with a conflict on `Notes/a.md` ("a b c" on the Mac, "a PHONE c" on the phone, base "a b c" with
    /// the middle line changed on both sides); the phone found it.
    private struct Fixture {
        var mac: TestDevice
        var phone: TestDevice
        var conflict: SyncConflict
    }

    private func conflict() async throws -> Fixture {
        let mac = TestDevice("Mac", server: server, clock: clock)
        let phone = TestDevice("Phone", server: server, clock: clock)
        await mac.edit("Notes/a.md", "a\nb\nc\n")
        try await mac.sync()
        try await phone.sync()
        await mac.edit("Notes/a.md", "a\nMAC\nc\n")
        await phone.edit("Notes/a.md", "a\nPHONE\nc\n")
        try await mac.sync()
        let report = try await phone.sync()
        #expect(report.conflicts.count == 1)
        let open = try await phone.engine.conflicts()
        return Fixture(mac: mac, phone: phone, conflict: try #require(open.first))
    }

    @Test func openConflictsAreListedWithTheirDetail() async throws {
        let fixture = try await conflict()
        let (phone, found) = (fixture.phone, fixture.conflict)
        #expect(found.path == "Notes/a.md" && found.isOpen)
        #expect(found.copyPath.hasPrefix("Notes/a (conflict Phone "))
        #expect(found.device == "Phone")
        let detail = try await phone.engine.detail(of: found.id)
        #expect(detail.local == Data("a\nPHONE\nc\n".utf8))
        #expect(detail.remote == Data("a\nMAC\nc\n".utf8))
        #expect(detail.base == Data("a\nb\nc\n".utf8))
        #expect(detail.currentLocal == detail.local)
        #expect(detail.currentCopy == detail.remote)
        // The three versions are in the history of the device, too.
        let reasons = try await phone.versions.versions(of: "Notes/a.md").map(\.reason)
        #expect(reasons.contains(.conflictLocal) && reasons.contains(.conflictRemote))
    }

    /// Devices in different languages share a vault: each names its own copies, a copy of the other word is an ordinary
    /// note for both, keeps its name and can be the subject of a conflict and of its resolution.
    @Test(arguments: [(TextLanguage.czech, TextLanguage.english), (.english, .czech)])
    func devicesInDifferentLanguagesShareTheCopiesOfBoth(first: TextLanguage, second: TextLanguage) async throws {
        let mac = TestDevice("Mac", server: server, clock: clock, options: { $0.language = first })
        let phone = TestDevice("Phone", server: server, clock: clock, options: { $0.language = second })
        func collide(on path: String, winner: TestDevice, finder: TestDevice) async throws -> SyncConflict {
            await winner.edit(path, "a\nWINNER \(path)\nc\n")
            await finder.edit(path, "a\nFINDER \(path)\nc\n")
            try await winner.sync()
            #expect(try await finder.sync().conflicts.count == 1)
            let open = try await finder.engine.conflicts().filter { $0.path == path && $0.isOpen }
            try await winner.sync()
            return try #require(open.first)
        }
        await mac.edit("a.md", "a\nb\nc\n")
        await mac.edit("b.md", "a\nb\nc\n")
        try await mac.sync()
        try await phone.sync()
        let onPhone = try await collide(on: "a.md", winner: mac, finder: phone)
        let onMac = try await collide(on: "b.md", winner: phone, finder: mac)
        #expect(onPhone.copyPath.hasPrefix("a (\(second.conflictWord) Phone "))
        #expect(onMac.copyPath.hasPrefix("b (\(first.conflictWord) Mac "))
        let all = ["a.md", "b.md", onPhone.copyPath, onMac.copyPath].sorted()
        #expect(await server.paths().sorted() == all)
        #expect(await mac.local.paths().sorted() == all)
        #expect(await phone.local.paths().sorted() == all)

        // A conflict on the copy the other device made, then every conflict is resolved where it was found.
        let nested = try await collide(on: onPhone.copyPath, winner: phone, finder: mac)
        #expect(nested.copyPath.contains(" (\(second.conflictWord) Phone "))
        #expect(nested.copyPath.contains(" (\(first.conflictWord) Mac "))
        try await mac.engine.resolve(nested.id, with: .keepMine)
        try await mac.engine.resolve(onMac.id, with: .keepRemote)
        try await mac.sync()
        try await phone.sync()
        let left = ["a.md", "b.md", onPhone.copyPath].sorted()
        #expect(await server.paths().sorted() == left)
        #expect(await phone.local.paths().sorted() == left)
        #expect(await phone.local.text("b.md") == "a\nWINNER b.md\nc\n")
    }

    /// A locked note stays a locked note, and an entry of a journal an entry: `.md` stays before `.n62lock`.
    @Test func theCopyOfALockedFileKeepsItsWholeExtension() async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        let phone = TestDevice("Phone", server: server, clock: clock)
        for path in ["Trip/2026-12-29.md.n62lock", "Trip/attachments/pic.png.n62lock"] {
            await mac.edit(path, "N62LOCK mac")
            await phone.edit(path, "N62LOCK phone")
        }
        try await mac.sync()
        let copies = try await phone.sync().conflicts.map(\.copyPath).sorted()
        try #require(copies.count == 2)
        #expect(copies[0].hasPrefix("Trip/2026-12-29 (conflict Phone ") && copies[0].hasSuffix(").md.n62lock"))
        #expect(JournalEntryName.entry(at: String(copies[0].dropFirst(5))) != nil, "\(copies[0])")
        #expect(copies[1].hasPrefix("Trip/attachments/pic (conflict Phone ") && copies[1].hasSuffix(").png.n62lock"))
    }

    @Test func theSizesOfTheVersionsAreKnownWithoutLoadingThem() async throws {
        let fixture = try await conflict()
        let sizes = try await fixture.phone.engine.versionSizes(of: fixture.conflict.id)
        #expect(sizes == ConflictVersionSizes(base: 6, local: 10, remote: 8))
    }

    @Test func fileStorageReportsTheSizeOfABaseContent() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = FileSyncStateStorage(directory: folder)
        let data = Data("hello".utf8)
        let hash = ContentHash.sha256Hex(data)
        try await storage.saveBaseContent(data, hash: hash)
        #expect(try await storage.baseContentSize(hash: hash) == 5)
        #expect(try await storage.baseContentSize(hash: String(repeating: "a", count: 64)) == nil)
        #expect(try await storage.baseContentSize(hash: "../x") == nil)
    }

    @Test func theListSurvivesARestartOfTheEngine() async throws {
        let fixture = try await conflict()
        let (phone, found) = (fixture.phone, fixture.conflict)
        let again = SyncEngine(
            local: phone.local, adapter: InMemorySyncAdapter(server: server), storage: phone.storage,
            options: SyncOptions(deviceName: "Phone"), clock: { [clock] in clock.now })
        #expect(try await again.conflicts().map(\.id) == [found.id])
        #expect(try await again.detail(of: found.id).remote == Data("a\nMAC\nc\n".utf8))
        // And it is still there after a synchronization that does not touch the file (contents are not pruned).
        try await phone.sync()
        #expect(try await phone.engine.detail(of: found.id).base == Data("a\nb\nc\n".utf8))
    }

    @Test func keepMineRemovesTheCopyEverywhereAfterSync() async throws {
        let fixture = try await conflict()
        let (mac, phone, found) = (fixture.mac, fixture.phone, fixture.conflict)
        try await phone.sync()  // the copy reaches the server
        #expect(await server.text(found.copyPath) == "a\nMAC\nc\n")
        try await phone.engine.resolve(found.id, with: .keepMine)
        #expect(await phone.local.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await phone.local.text(found.copyPath) == nil)
        #expect(await phone.local.trashed.map(\.path).contains(found.copyPath))
        #expect(try await phone.engine.conflicts().isEmpty)

        try await phone.sync()
        try await mac.sync()
        try await phone.sync()
        #expect(await server.paths() == ["Notes/a.md"])
        #expect(await server.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await mac.local.paths() == ["Notes/a.md"])
        #expect(await mac.local.text("Notes/a.md") == "a\nPHONE\nc\n")
    }

    @Test func keepRemoteReplacesTheLocalFileAndKeepsItInTheHistory() async throws {
        let fixture = try await conflict()
        let (mac, phone, found) = (fixture.mac, fixture.phone, fixture.conflict)
        try await phone.engine.resolve(found.id, with: .keepRemote)
        #expect(await phone.local.text("Notes/a.md") == "a\nMAC\nc\n")
        #expect(await phone.local.text(found.copyPath) == nil)
        // The replaced local version is in the history (saved when the conflict arose, so it is not saved twice).
        let history = try await phone.versions.versions(of: "Notes/a.md")
        let replaced = try #require(history.first { $0.hash == found.localHash })
        #expect(try await phone.versions.data(for: replaced) == Data("a\nPHONE\nc\n".utf8))

        try await phone.sync()
        try await mac.sync()
        try await phone.sync()
        #expect(await server.paths() == ["Notes/a.md"])
        #expect(await server.text("Notes/a.md") == "a\nMAC\nc\n")
        #expect(await mac.local.text("Notes/a.md") == "a\nMAC\nc\n")
    }

    @Test func keepBothLeavesBothFilesAsOrdinaryNotes() async throws {
        let fixture = try await conflict()
        let (mac, phone, found) = (fixture.mac, fixture.phone, fixture.conflict)
        try await phone.engine.resolve(found.id, with: .keepBoth)
        #expect(try await phone.engine.conflicts().isEmpty)
        try await phone.sync()
        try await mac.sync()
        #expect(await mac.local.text(found.copyPath) == "a\nMAC\nc\n")
        #expect(await mac.local.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await server.paths().count == 2)
    }

    @Test func aCustomResultReplacesTheFileAndTheCopyGoes() async throws {
        let fixture = try await conflict()
        let (mac, phone, found) = (fixture.mac, fixture.phone, fixture.conflict)
        let merged = Data("a\nPHONE and MAC\nc\n".utf8)
        try await phone.engine.resolve(found.id, with: .custom(merged))
        #expect(await phone.local.data("Notes/a.md") == merged)
        #expect(await phone.local.text(found.copyPath) == nil)
        try await phone.sync()
        try await mac.sync()
        #expect(await mac.local.data("Notes/a.md") == merged)
        #expect(await server.paths() == ["Notes/a.md"])
    }

    @Test func aResolvedConflictCanBeTakenBack() async throws {
        let fixture = try await conflict()
        let (phone, found) = (fixture.phone, fixture.conflict)
        try await phone.engine.resolve(found.id, with: .keepRemote)
        let resolved = try #require(try await phone.engine.conflicts(includeResolved: true).first)
        #expect(resolved.resolution == .keepRemote && resolved.resolvedAt != nil)
        #expect(try await phone.engine.conflicts().isEmpty)

        try await phone.engine.undoResolution(of: found.id)
        #expect(await phone.local.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await phone.local.text(found.copyPath) == "a\nMAC\nc\n")
        let reopened = try #require(try await phone.engine.conflicts().first)
        #expect(reopened.id == found.id && reopened.isOpen)
        // And it can be resolved the other way.
        try await phone.engine.resolve(found.id, with: .keepMine)
        #expect(await phone.local.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await phone.local.text(found.copyPath) == nil)
    }

    @Test func undoRefusesWhenTheFileChangedAfterTheResolution() async throws {
        let fixture = try await conflict()
        let (phone, found) = (fixture.phone, fixture.conflict)
        try await phone.engine.resolve(found.id, with: .keepRemote)
        await phone.edit("Notes/a.md", "typed after resolving\n")
        await #expect(throws: ConflictError.changedMeanwhile("Notes/a.md")) {
            try await phone.engine.undoResolution(of: found.id)
        }
        #expect(await phone.local.text("Notes/a.md") == "typed after resolving\n")
    }

    @Test func actionsOnTheWrongConflictOrState() async throws {
        let fixture = try await conflict()
        let (phone, found) = (fixture.phone, fixture.conflict)
        await #expect(throws: ConflictError.notFound("nope")) {
            try await phone.engine.resolve("nope", with: .keepBoth)
        }
        await #expect(throws: ConflictError.notResolved(found.id)) {
            try await phone.engine.undoResolution(of: found.id)
        }
        try await phone.engine.resolve(found.id, with: .keepBoth)
        await #expect(throws: ConflictError.notOpen(found.id)) {
            try await phone.engine.resolve(found.id, with: .keepMine)
        }
    }

    @Test func resolvingNeverOverwritesAFileThatChangedMeanwhile() async throws {
        let fixture = try await conflict()
        let (phone, found) = (fixture.phone, fixture.conflict)
        let once = OnceFlag()
        await phone.local.setBeforeOperation { store, operation in
            if operation == "write", once.take() { await store.put("Notes/a.md", "typed during the resolution\n") }
        }
        await #expect(throws: ConflictError.changedMeanwhile("Notes/a.md")) {
            try await phone.engine.resolve(found.id, with: .keepRemote)
        }
        await phone.local.setBeforeOperation(nil)
        #expect(await phone.local.text("Notes/a.md") == "typed during the resolution\n")
        #expect(try await phone.engine.conflicts().map(\.id) == [found.id])  // still open
    }

    @Test func resolvedConflictsExpireAfterThirtyDays() async throws {
        let fixture = try await conflict()
        let (phone, found) = (fixture.phone, fixture.conflict)
        try await phone.engine.resolve(found.id, with: .keepBoth)
        clock.advance(by: 29 * 86400)
        try await phone.engine.sync()
        #expect(try await phone.engine.conflicts(includeResolved: true).count == 1)
        clock.advance(by: 2 * 86400)
        try await phone.engine.sync()
        #expect(try await phone.engine.conflicts(includeResolved: true).isEmpty)
        // Their contents are pruned with them (the state keeps what the entries and conflicts use).
        let baseHash = try #require(found.baseHash)
        let baseContent = try await phone.storage.baseContent(hash: baseHash)
        #expect(baseContent == nil)
    }

    @Test func conflictsOfNonTextFilesHaveNoBase() async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        let phone = TestDevice("Phone", server: server, clock: clock)
        await mac.edit("scan.pdf", "v1")
        try await mac.sync()
        try await phone.sync()
        await mac.edit("scan.pdf", "mac")
        await phone.edit("scan.pdf", "phone")
        try await mac.sync()
        try await phone.sync()
        let found = try #require(try await phone.engine.conflicts().first)
        let detail = try await phone.engine.detail(of: found.id)
        #expect(detail.base == nil)
        #expect(detail.local == Data("phone".utf8) && detail.remote == Data("mac".utf8))
    }

    @Test func conflictOfFilesCreatedOnBothSidesHasNoBaseHash() async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        let phone = TestDevice("Phone", server: server, clock: clock)
        await mac.edit("new.md", "mac\n")
        await phone.edit("new.md", "phone\n")
        try await mac.sync()
        try await phone.sync()
        let found = try #require(try await phone.engine.conflicts().first)
        #expect(found.baseHash == nil)
        #expect(try await phone.engine.detail(of: found.id).base == nil)
    }

    @Test func copyEditedWhileItIsBeingPreservedIsNotTrashed() async throws {
        let fixture = try await conflict()
        let (phone, found) = (fixture.phone, fixture.conflict)
        struct EditingHistory: SyncHistory {
            let local: InMemoryLocalStore
            func preserve(path: String, data: Data, reason: SyncHistoryReason) async throws {
                await local.put(path, "edited meanwhile\n")
            }
        }
        let engine = SyncEngine(
            local: phone.local, adapter: InMemorySyncAdapter(server: server), storage: phone.storage,
            history: EditingHistory(local: phone.local), options: SyncOptions(deviceName: "Phone"),
            clock: { [clock] in clock.now })
        await #expect(throws: ConflictError.changedMeanwhile(found.copyPath)) {
            try await engine.resolve(found.id, with: .keepMine)
        }
        #expect(await phone.local.text(found.copyPath) == "edited meanwhile\n")
        #expect(await phone.local.trashed.isEmpty)
    }
}
