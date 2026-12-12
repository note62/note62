import Foundation
import SyncKit
import Testing

@testable import SharedUI

/// A phone and a Mac over a server in memory; the phone is the device under test and found the conflict on
/// `Notes/a.md` (base "a b c", Mac "a MAC c", phone "a PHONE c").
@MainActor
private struct ConflictRig {
    let server = InMemoryRemoteServer()
    let clock = SyncKit.TestClock()
    let local: InMemoryLocalStore
    let history = InMemorySyncHistory()
    let engine: SyncEngine
    let mac: SyncEngine
    let macLocal: InMemoryLocalStore
    let path: String

    init(
        path: String = "Notes/a.md", base: Data = Data("a\nb\nc\n".utf8), mine: Data = Data("a\nPHONE\nc\n".utf8),
        theirs: Data = Data("a\nMAC\nc\n".utf8)
    ) async throws {
        self.path = path
        let clock = clock
        let now: @Sendable () -> Double = { clock.now }
        local = InMemoryLocalStore(clock: clock)
        macLocal = InMemoryLocalStore(clock: clock)
        engine = SyncEngine(
            local: local, adapter: InMemorySyncAdapter(server: server), storage: InMemoryStateStorage(),
            history: history, options: SyncOptions(deviceName: "Phone"), clock: now)
        mac = SyncEngine(
            local: macLocal, adapter: InMemorySyncAdapter(server: server), storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: "Mac"), clock: now)
        await macLocal.put(path, base)
        try await step(mac)
        try await step(engine)
        await macLocal.put(path, theirs)
        await local.put(path, mine)
        try await step(mac)
        try await step(engine)
    }

    private func step(_ engine: SyncEngine) async throws {
        clock.advance(by: 10)
        try await engine.sync()
    }

    func model(
        environment: ConflictEnvironment = ConflictEnvironment(),
        didChange: @escaping @MainActor (Int) -> Void = { _ in }
    ) -> ConflictsModel {
        let engine = engine
        return ConflictsModel(
            engine: { engine }, environment: environment, busyRetries: 0, busyPause: .zero, didChange: didChange)
    }

    func copyPath() async throws -> String {
        try #require(try await engine.conflicts().first).copyPath
    }
}

@MainActor
@Suite struct ConflictsModelTests {
    @Test func theListAndThePreviewShowBothVersionsSideBySide() async throws {
        let rig = try await ConflictRig()
        var counts: [Int] = []
        let model = rig.model(didChange: { counts.append($0) })
        await model.reload()
        let row = try #require(model.open.first)
        #expect(model.open.count == 1 && model.resolved.isEmpty)
        #expect(row.path == "Notes/a.md" && row.name == "a.md" && row.folder == "Notes" && row.device == "Phone")
        #expect(model.selection == row.id)
        let preview = try #require(model.preview)
        #expect(preview.mine == .text("a\nPHONE\nc\n") && preview.remote == .text("a\nMAC\nc\n"))
        #expect(preview.base == "a\nb\nc\n")
        #expect(preview.rows.map(\.kind) == [.same, .changed, .same])
        #expect(preview.rows[1].mine == "PHONE" && preview.rows[1].remote == "MAC")
        #expect(!preview.mineChangedSinceConflict && !preview.isHidden)
        #expect(counts == [1])
    }

    @Test func keepMineKeepsTheLocalFileAndTrashesTheCopy() async throws {
        let rig = try await ConflictRig()
        let copy = try await rig.copyPath()
        let model = rig.model()
        await model.reload()
        await model.resolve(.keepMine)
        #expect(model.problem == nil)
        #expect(await rig.local.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await rig.local.text(copy) == nil)
        #expect(model.open.isEmpty && model.resolved.count == 1)
        #expect(model.resolved.first?.resolution == .keepMine)
    }

    @Test func keepRemoteReplacesTheLocalFileAndKeepsTheOldOneInTheHistory() async throws {
        let rig = try await ConflictRig()
        let copy = try await rig.copyPath()
        let model = rig.model()
        await model.reload()
        await model.resolve(.keepRemote)
        #expect(model.problem == nil)
        #expect(await rig.local.text("Notes/a.md") == "a\nMAC\nc\n")
        #expect(await rig.local.text(copy) == nil)
        let saved = await rig.history.records.filter { $0.reason == .beforeConflictResolution }.map(\.data)
        #expect(saved.contains(Data("a\nPHONE\nc\n".utf8)))
        #expect(model.resolved.first?.resolution == .keepRemote)
    }

    @Test func keepBothChangesNoFile() async throws {
        let rig = try await ConflictRig()
        let copy = try await rig.copyPath()
        let model = rig.model()
        await model.reload()
        await model.resolve(.keepBoth)
        #expect(model.problem == nil)
        #expect(await rig.local.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await rig.local.text(copy) == "a\nMAC\nc\n")
        #expect(model.open.isEmpty && model.resolved.first?.resolution == .keepBoth)
    }

    @Test func aResolutionCanBeTakenBack() async throws {
        let rig = try await ConflictRig()
        let copy = try await rig.copyPath()
        let model = rig.model()
        await model.reload()
        await model.resolve(.keepRemote)
        let id = try #require(model.resolved.first?.id)
        await model.undo(id)
        #expect(model.problem == nil)
        #expect(await rig.local.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await rig.local.text(copy) == "a\nMAC\nc\n")
        #expect(model.open.map(\.id) == [id] && model.resolved.isEmpty)
        #expect(model.selection == id)
    }

    @Test func nothingIsSelectedAfterTheLastConflictIsSettled() async throws {
        let rig = try await ConflictRig()
        let model = rig.model()
        await model.reload()
        await model.resolve(.keepMine)
        #expect(model.selection == nil && model.preview == nil)
    }

    // MARK: Open note

    @Test func anOpenNoteWithUnsavedChangesIsSavedThroughTheEditorBeforeTheRemoteVersionReplacesIt() async throws {
        let rig = try await ConflictRig()
        let local = rig.local
        var state = ConflictNoteState.dirty
        var saved: [String] = []
        let environment = ConflictEnvironment(
            noteState: { path in path == "Notes/a.md" ? state : .closed },
            saveNote: { path in
                saved.append(path)
                state = .clean
                // The editor writes what was typed (the file is changed only by the editor).
                await local.put(path, "a\nTYPED\nc\n")
                return true
            })
        let model = rig.model(environment: environment)
        await model.reload()
        #expect(model.selectedNoteIsDirty)
        await model.resolve(.keepRemote)
        #expect(saved == ["Notes/a.md"])
        // The typed text was not lost: it is in the history, and the remote version replaced the file.
        let kept = await rig.history.records.filter { $0.reason == .beforeConflictResolution }.map(\.data)
        #expect(model.problem == nil)
        #expect(kept.contains(Data("a\nTYPED\nc\n".utf8)))
        #expect(await rig.local.text("Notes/a.md") == "a\nMAC\nc\n")
    }

    @Test func keepMineNeverTouchesTheOpenNote() async throws {
        let rig = try await ConflictRig()
        var saved = 0
        let environment = ConflictEnvironment(
            noteState: { $0 == "Notes/a.md" ? .dirty : .closed },
            saveNote: { _ in
                saved += 1; return true
            })
        let model = rig.model(environment: environment)
        await model.reload()
        await model.resolve(.keepMine)
        #expect(saved == 0 && model.problem == nil)
        #expect(await rig.local.text("Notes/a.md") == "a\nPHONE\nc\n")
    }

    @Test func aNoteThatCannotBeSavedBlocksTheResolution() async throws {
        let rig = try await ConflictRig()
        let copy = try await rig.copyPath()
        let environment = ConflictEnvironment(
            noteState: { $0 == "Notes/a.md" ? .dirty : .closed }, saveNote: { _ in false })
        let model = rig.model(environment: environment)
        await model.reload()
        await model.resolve(.keepRemote)
        #expect(model.problem == .unsavedNote("Notes/a.md"))
        #expect(model.open.count == 1)
        #expect(await rig.local.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(await rig.local.text(copy) == "a\nMAC\nc\n")
    }

    @Test func anEditorWithItsOwnConflictBlocksTheResolution() async throws {
        let rig = try await ConflictRig()
        let environment = ConflictEnvironment(noteState: { $0 == "Notes/a.md" ? .blocked : .closed })
        let model = rig.model(environment: environment)
        await model.reload()
        await model.resolve(.keepRemote)
        #expect(model.problem == .unsavedNote("Notes/a.md"))
        #expect(model.open.count == 1)
        #expect(await rig.local.text("Notes/a.md") == "a\nPHONE\nc\n")
    }

    // MARK: Locked notes

    private static let lockedPath = "Secret.md.n62lock"

    private static func encrypted(_ text: String) -> Data { Data("N62-ENCRYPTED:".utf8) + Data(text.utf8) }

    private static let decrypt: @Sendable (Data) throws -> Data = { data in
        let prefix = Data("N62-ENCRYPTED:".utf8)
        guard data.starts(with: prefix) else { throw CocoaError(.fileReadCorruptFile) }
        return data.dropFirst(prefix.count)
    }

    private func lockedRig() async throws -> ConflictRig {
        try await ConflictRig(
            path: Self.lockedPath, base: Self.encrypted("base"), mine: Self.encrypted("my secret"),
            theirs: Self.encrypted("their secret"))
    }

    @Test func aLockedNoteShowsNoContentWhileTheVaultIsLocked() async throws {
        let rig = try await lockedRig()
        let model = rig.model()
        await model.reload()
        let row = try #require(model.open.first)
        #expect(row.isLocked)
        let preview = try #require(model.preview)
        #expect(preview.mine == .locked && preview.remote == .locked && preview.isHidden)
        #expect(preview.base == nil && preview.rows.isEmpty)
    }

    @Test func aLockedNoteIsShownOnceTheVaultIsUnlocked() async throws {
        let rig = try await lockedRig()
        let model = rig.model(environment: ConflictEnvironment(decrypt: { Self.decrypt }))
        await model.reload()
        let preview = try #require(model.preview)
        #expect(preview.mine == .text("my secret") && preview.remote == .text("their secret"))
        #expect(!preview.isHidden)
    }

    @Test func aLockedNoteWithAnotherKeyIsNotShown() async throws {
        let rig = try await lockedRig()
        let wrong: @Sendable (Data) throws -> Data = { _ in throw CocoaError(.fileReadCorruptFile) }
        let model = rig.model(environment: ConflictEnvironment(decrypt: { wrong }))
        await model.reload()
        #expect(model.preview?.mine == .undecryptable && model.preview?.remote == .undecryptable)
    }

    @Test func aLockedConflictCanBeSettledWithoutShowingItsContent() async throws {
        let rig = try await lockedRig()
        let model = rig.model()
        await model.reload()
        await model.resolve(.keepRemote)
        #expect(model.problem == nil)
        #expect(await rig.local.data(Self.lockedPath) == Self.encrypted("their secret"))
    }

    // MARK: Elsewhere

    @Test func aConflictSettledMeanwhileElsewhereReloadsTheList() async throws {
        let rig = try await ConflictRig()
        let model = rig.model()
        await model.reload()
        let id = try #require(model.open.first?.id)
        // Another window (or a run) settles it after this window loaded the list.
        try await rig.engine.resolve(id, with: .keepMine)
        await model.resolve(.keepRemote)
        #expect(model.problem == .alreadyResolved)
        #expect(model.open.isEmpty)
        #expect(await rig.local.text("Notes/a.md") == "a\nPHONE\nc\n")
    }

    @Test func theLocalFileEditedAfterTheConflictIsShownAsItIsNow() async throws {
        let rig = try await ConflictRig()
        let model = rig.model()
        await model.reload()
        await rig.local.put("Notes/a.md", "a\nPHONE 2\nc\n")
        await model.reload()
        #expect(model.preview?.mine == .text("a\nPHONE 2\nc\n"))
        #expect(model.preview?.mineChangedSinceConflict == true)
    }

    @Test func aBinaryFileShowsOnlyItsSize() async throws {
        let bytes = Data([0xFF, 0xFE, 0x00, 0x81])
        let rig = try await ConflictRig(
            path: "Images/p.png", base: Data([1]), mine: bytes, theirs: Data([0xFF, 0xFE, 0x00]))
        let model = rig.model()
        await model.reload()
        #expect(model.preview?.mine == .binary(byteCount: 4))
        #expect(model.preview?.remote == .binary(byteCount: 3))
        #expect(model.preview?.remoteReceived == model.selectedRow?.createdAt)
        #expect(model.preview?.rows.isEmpty == true)
    }
}

@Suite struct ConflictDiffTests {
    @Test func identicalTextsHaveOnlyCommonRows() {
        let rows = ConflictDiff.rows(mine: "a\nb\n", remote: "a\nb\n")
        #expect(rows.map(\.kind) == [.same, .same])
    }

    @Test func changedLinesAreSideBySideAndTheRestStaysAlone() {
        let rows = ConflictDiff.rows(mine: "a\nx\ny\nc\n", remote: "a\nz\nc\nd\n")
        #expect(rows.map(\.kind) == [.same, .changed, .onlyMine, .same, .onlyRemote])
        #expect(rows[1].mine == "x" && rows[1].remote == "z")
        #expect(rows[2].remote == nil && rows[4].mine == nil)
    }

    @Test func anEmptySideIsAllAdded() {
        #expect(ConflictDiff.rows(mine: "", remote: "a\nb").map(\.kind) == [.onlyRemote, .onlyRemote])
    }
}
