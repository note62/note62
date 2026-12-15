// swiftlint:disable file_length type_body_length
import Foundation
import SyncKit
import Testing

@testable import SharedUI

/// The history of the tests; a test can make something happen while the engine saves a file there (a user editing
/// at the wrong moment).
final class HookedHistory: SyncHistory, @unchecked Sendable {
    let inner = InMemorySyncHistory()
    private let lock = NSLock()
    private var hook: (@Sendable (String) async -> Void)?

    func onPreserve(_ hook: @escaping @Sendable (String) async -> Void) { lock.withLock { self.hook = hook } }

    func preserve(path: String, data: Data, reason: SyncHistoryReason) async throws {
        try await inner.preserve(path: path, data: data, reason: reason)
        let hook = lock.withLock { self.hook }
        await hook?(path)
    }
}

/// A phone and a Mac over a server in memory; the phone is the device under test and found the conflict on
/// `Notes/a.md` (base "a b c", Mac "a MAC c", phone "a PHONE c").
@MainActor
private struct ConflictRig {
    let server = InMemoryRemoteServer()
    let clock = SyncKit.TestClock()
    let local: InMemoryLocalStore
    let history = HookedHistory()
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
        let saved = await rig.history.inner.records.filter { $0.reason == .beforeConflictResolution }.map(\.data)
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
        let kept = await rig.history.inner.records.filter { $0.reason == .beforeConflictResolution }.map(\.data)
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

    @Test func aBinaryFileShowsOnlyItsSizeAndIsNeverRead() async throws {
        let bytes = Data([0xFF, 0xFE, 0x00, 0x81])
        let rig = try await ConflictRig(
            path: "Images/p.png", base: Data([1]), mine: bytes, theirs: Data([0xFF, 0xFE, 0x00]))
        let copy = try await rig.copyPath()
        let when = Date(timeIntervalSince1970: 1_000)
        let infos = ["Images/p.png": ConflictFileInfo(size: 4, modified: when), copy: ConflictFileInfo(size: 3)]
        let model = rig.model(environment: ConflictEnvironment(fileInfo: { infos[$0] }))
        await model.reload()
        let preview = try #require(model.preview)
        #expect(preview.mine == .binary(byteCount: 4) && preview.remote == .binary(byteCount: 3))
        #expect(preview.isSizeOnly && preview.rows.isEmpty && preview.base == nil)
        #expect(preview.mineModified == when)
        #expect(preview.remoteReceived == model.selectedRow?.createdAt)
    }

    @Test func aCopyThatGrewOnTheDiskIsNotReadEither() async throws {
        let rig = try await ConflictRig()
        let copy = try await rig.copyPath()
        let infos = [
            "Notes/a.md": ConflictFileInfo(size: 10),
            copy: ConflictFileInfo(size: Int64(ConflictsModel.maxTextBytes + 1)),
        ]
        let model = rig.model(environment: ConflictEnvironment(fileInfo: { infos[$0] }))
        await model.reload()
        let preview = try #require(model.preview)
        #expect(preview.isSizeOnly && preview.rows.isEmpty)
        #expect(preview.mine == .tooLarge(byteCount: 10) && preview.remote == .tooLarge(byteCount: 8))
        #expect(preview.remoteCopyDiffers)
    }

    @Test func aTextThatIsAloneIsNotComparedWhenItHasTooManyLines() async throws {
        let lines = (0...ConflictsModel.maxTextLines).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let rig = try await ConflictRig(base: Data("x\n".utf8), mine: Data("y\n".utf8), theirs: Data(lines.utf8))
        await rig.local.remove("Notes/a.md")
        let model = rig.model()
        await model.reload()
        let preview = try #require(model.preview)
        #expect(preview.mine == .missing && preview.remote == .tooLarge(byteCount: lines.utf8.count))
        #expect(preview.rows.isEmpty)
    }

    @Test func theRemoteVersionOfABinaryFileIsTheStoredOneNotTheEditedCopy() async throws {
        let rig = try await ConflictRig(
            path: "Images/p.png", base: Data([1]), mine: Data([0xFF, 0xFE, 0x00, 0x81]),
            theirs: Data([0xFF, 0xFE, 0x00]))
        let copy = try await rig.copyPath()
        let mine = ConflictFileInfo(size: 4)
        // The copy was replaced by a bigger file.
        let edited = ["Images/p.png": mine, copy: ConflictFileInfo(size: 9_000)]
        var model = rig.model(environment: ConflictEnvironment(fileInfo: { edited[$0] }))
        await model.reload()
        #expect(model.preview?.remote == .binary(byteCount: 3))
        #expect(model.preview?.remoteCopyDiffers == true)
        // Deleted: the stored version is still what Keep Remote installs.
        let gone = ["Images/p.png": mine]
        model = rig.model(environment: ConflictEnvironment(fileInfo: { gone[$0] }))
        await model.reload()
        #expect(model.preview?.remote == .binary(byteCount: 3) && model.preview?.remoteCopyDiffers == true)
        // As it arrived: nothing to warn about.
        let same = ["Images/p.png": mine, copy: ConflictFileInfo(size: 3)]
        model = rig.model(environment: ConflictEnvironment(fileInfo: { same[$0] }))
        await model.reload()
        #expect(model.preview?.remoteCopyDiffers == false)
    }

    @Test func anEditedTextCopyIsReportedToo() async throws {
        let rig = try await ConflictRig()
        let copy = try await rig.copyPath()
        let model = rig.model()
        await model.reload()
        #expect(model.preview?.remoteCopyDiffers == false)
        await rig.local.put(copy, "edited by hand\n")
        await model.reload()
        #expect(model.preview?.remote == .text("a\nMAC\nc\n") && model.preview?.remoteCopyDiffers == true)
    }

    // MARK: A side that is gone

    @Test func aNoteThatIsGoneHereStillShowsTheRemoteText() async throws {
        let rig = try await ConflictRig()
        await rig.local.remove("Notes/a.md")
        let model = rig.model()
        await model.reload()
        let preview = try #require(model.preview)
        #expect(preview.mine == .missing && preview.remote == .text("a\nMAC\nc\n"))
        #expect(preview.rows.map(\.kind) == [.onlyRemote, .onlyRemote, .onlyRemote])
        #expect(preview.rows.map(\.remote) == ["a", "MAC", "c"])
        // Keep Mine keeps it deleted (the remote copy goes to the trash), Keep Remote brings the note back.
        await model.resolve(.keepMine)
        #expect(model.problem == nil && model.open.isEmpty)
        #expect(await rig.local.text("Notes/a.md") == nil)
    }

    @Test func keepRemoteBringsBackANoteThatIsGoneHere() async throws {
        let rig = try await ConflictRig()
        await rig.local.remove("Notes/a.md")
        let model = rig.model()
        await model.reload()
        await model.resolve(.keepRemote)
        #expect(model.problem == nil)
        #expect(await rig.local.text("Notes/a.md") == "a\nMAC\nc\n")
    }

    @Test func aSettledConflictWhoseNoteWasDeletedStillShowsTheRemoteText() async throws {
        let rig = try await ConflictRig()
        let model = rig.model()
        await model.reload()
        await model.resolve(.keepBoth)
        await rig.local.remove("Notes/a.md")
        let id = try #require(model.resolved.first?.id)
        await model.select(id)
        #expect(model.preview?.mine == .missing && model.preview?.rows.isEmpty == false)
    }

    // MARK: Large files

    @Test func aTextOverTheLimitShowsOnlyItsSize() async throws {
        let rig = try await ConflictRig()
        let copy = try await rig.copyPath()
        let big = Int64(ConflictsModel.maxTextBytes + 1)
        let infos = ["Notes/a.md": ConflictFileInfo(size: big), copy: ConflictFileInfo(size: 12)]
        let model = rig.model(environment: ConflictEnvironment(fileInfo: { infos[$0] }))
        await model.reload()
        let preview = try #require(model.preview)
        // The remote size is the one of the stored version (8 bytes), not of the copy on the disk.
        #expect(preview.mine == .tooLarge(byteCount: Int(big)) && preview.remote == .tooLarge(byteCount: 8))
        #expect(preview.isSizeOnly && preview.rows.isEmpty)
        // The choice is still there.
        await model.resolve(.keepMine)
        #expect(model.problem == nil && model.open.isEmpty)
    }

    @Test func aTextWithTooManyLinesIsNotCompared() async throws {
        let lines = (0...ConflictsModel.maxTextLines).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let rig = try await ConflictRig(base: Data("x\n".utf8), mine: Data(lines.utf8), theirs: Data("y\n".utf8))
        let model = rig.model()
        await model.reload()
        let preview = try #require(model.preview)
        #expect(preview.mine == .tooLarge(byteCount: lines.utf8.count) && preview.remote == .tooLarge(byteCount: 2))
        #expect(preview.rows.isEmpty && preview.base == nil)
    }

    // MARK: Lock

    @Test func lockingTheVaultDropsWhatWasDecryptedForTheWindow() async throws {
        let rig = try await lockedRig()
        let keys = KeyBox(Self.decrypt)
        let model = rig.model(environment: ConflictEnvironment(decrypt: { keys.value }))
        await model.reload()
        #expect(model.preview?.mine == .text("my secret"))
        keys.value = nil  // ⌘L or the automatic locking
        await model.vaultLockDidChange()
        let preview = try #require(model.preview)
        #expect(preview.mine == .locked && preview.remote == .locked && preview.rows.isEmpty && preview.base == nil)
        keys.value = Self.decrypt  // unlocked again
        await model.vaultLockDidChange()
        #expect(model.preview?.mine == .text("my secret"))
    }

    @Test func aClosedWindowKeepsNoPreview() async throws {
        let rig = try await lockedRig()
        let model = rig.model(environment: ConflictEnvironment(decrypt: { Self.decrypt }))
        await model.reload()
        #expect(model.preview != nil)
        model.windowDidClose()
        #expect(model.preview == nil)
    }

    @Test func aLockDuringTheLoadingOfThePreviewNeverShowsTheDecryptedText() async throws {
        let rig = try await lockedRig()
        let keys = KeyBox(Self.decrypt)
        let gate = Gate()
        let access = GatedAccess(engine: rig.engine, gate: gate)
        let model = ConflictsModel(
            access: access, environment: ConflictEnvironment(decrypt: { keys.value }), busyRetries: 0, busyPause: .zero)
        await model.reload()
        #expect(model.preview?.mine == .text("my secret"))
        access.hold(call: access.calls + 2)  // the list, then the versions
        let loading = Task { await model.reload() }
        #expect(await eventually { gate.isWaiting })
        keys.value = nil  // locked while the engine is busy, and nobody noticed (no change reported)
        gate.open()
        await loading.value
        let preview = try #require(model.preview)
        #expect(preview.mine == .locked && preview.remote == .locked && preview.rows.isEmpty)
    }

    @Test func aWindowClosedWhileItWasLoadingStoresNothing() async throws {
        let rig = try await ConflictRig()
        let gate = Gate()
        let access = GatedAccess(engine: rig.engine, gate: gate)
        let model = ConflictsModel(access: access, busyRetries: 0, busyPause: .zero)
        access.hold(call: 2)
        let loading = Task { await model.reload() }
        #expect(await eventually { gate.isWaiting })
        model.windowDidClose()
        gate.open()
        await loading.value
        #expect(model.preview == nil)
        // Opened again, it reads again.
        await model.windowDidOpen()
        #expect(model.preview?.mine == .text("a\nPHONE\nc\n"))
    }

    @Test func aFailedReadIsForgottenWhenTheNextOneWorks() async throws {
        let rig = try await ConflictRig()
        let engine = rig.engine
        let calls = Tally()
        let model = ConflictsModel(
            engine: {
                calls.add()
                if calls.taken == 1 { throw CocoaError(.fileReadUnknown) }
                return engine
            }, busyRetries: 0, busyPause: .zero)
        await model.reload()
        #expect(model.problem != nil && !model.hasLoaded)
        await model.reload()
        #expect(model.problem == nil && model.hasLoaded && model.open.count == 1)
    }

    @Test func theSizesOfTheStoredVersionsDecideBeforeAnythingIsLoaded() async throws {
        let big = String(repeating: "x", count: ConflictsModel.maxTextBytes + 1) + "\n"
        let rig = try await ConflictRig(base: Data("x\n".utf8), mine: Data("small\n".utf8), theirs: Data(big.utf8))
        // The copy is gone from the disk (nothing to ask the disk), the stored version is huge.
        let model = rig.model()
        await model.reload()
        let preview = try #require(model.preview)
        #expect(preview.remote == .tooLarge(byteCount: big.utf8.count))
        #expect(preview.isSizeOnly && preview.rows.isEmpty && preview.base == nil)
    }

    // MARK: When an action fails halfway

    @Test func aFailureAfterTheFileWasReplacedPutsTheFileBack() async throws {
        let rig = try await ConflictRig()
        let copy = try await rig.copyPath()
        let model = rig.model()
        await model.reload()
        // The copy is edited while the engine saves it to the history: it must not be trashed unseen.
        rig.history.onPreserve { [local = rig.local] path in
            if path == copy { await local.put(copy, "edited by hand\n") }
        }
        await model.resolve(.keepRemote)
        #expect(model.problem == .changedMeanwhile(copy))
        // The engine took the replacement back: the file is as before and the conflict is still open.
        #expect(model.open.count == 1)
        #expect(await rig.local.text("Notes/a.md") == "a\nPHONE\nc\n")
        #expect(model.preview?.mine == .text("a\nPHONE\nc\n"))
        #expect(model.preview?.mineChangedSinceConflict != true)
        #expect(await rig.history.inner.records.contains { $0.data == Data("a\nPHONE\nc\n".utf8) })
    }

    @Test func anUndoOfAnOpenNoteSavesTheEditorFirst() async throws {
        let rig = try await ConflictRig()
        let saved = Tally()
        let model = rig.model(
            environment: ConflictEnvironment(
                noteState: { $0 == "Notes/a.md" ? .dirty : .closed },
                saveNote: { _ in
                    saved.add(); return true
                }))
        await model.reload()
        let id = try #require(model.open.first?.id)
        await model.resolve(.keepBoth)
        await model.undo(id)
        #expect(saved.taken == 0)  // keepBoth changed no file, so nothing to save
        await model.resolve(.keepRemote)
        #expect(saved.taken == 1)
        await model.undo(id)
        #expect(saved.taken == 2 && model.problem == nil)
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

/// The keys of the vault as the test changes them.
private final class KeyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: (@Sendable (Data) throws -> Data)?

    init(_ keys: (@Sendable (Data) throws -> Data)?) { self.keys = keys }

    var value: (@Sendable (Data) throws -> Data)? {
        get { lock.withLock { keys } }
        set { lock.withLock { keys = newValue } }
    }
}

private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var taken: Int { lock.withLock { value } }
    func add() { lock.withLock { value += 1 } }
}

/// The engine behind a gate: the call that the test chose waits until the test opens it.
private final class GatedAccess: ConflictEngineAccess, @unchecked Sendable {
    private let engine: SyncEngine
    private let gate: Gate
    private let lock = NSLock()
    private var count = 0
    private var held = 0

    init(engine: SyncEngine, gate: Gate) {
        self.engine = engine
        self.gate = gate
    }

    var calls: Int { lock.withLock { count } }
    func hold(call number: Int) { lock.withLock { held = number } }

    func withEngine<T: Sendable>(_ body: @Sendable (SyncEngine) async throws -> T) async throws -> T {
        let hold = lock.withLock { () -> Bool in
            count += 1
            return count == held
        }
        if hold { await gate.wait() }
        return try await body(engine)
    }
}
@MainActor
@Suite struct ConflictOwnershipRowTests {
    private func conflict(editIsRemote: Bool?) -> SyncConflict {
        var conflict = SyncConflict(
            id: "c", path: "Secret (konflikt).md.n62lock", copyPath: "Secret.md.n62lock", baseHash: nil, localHash: "a",
            remoteHash: "b", createdAt: 0, device: "Mac")
        conflict.isLockConflict = true
        conflict.editIsRemote = editIsRemote
        return conflict
    }

    /// A lock started here: the preview's "mine" is the locked note (`copyPath`), not the copy of the other edit.
    @Test func theRowOfALockStartedHereTakesMineFromTheLockedNote() {
        let model = ConflictsModel(engine: { throw CancellationError() }, environment: ConflictEnvironment())
        #expect(model.row(conflict(editIsRemote: true)).mineIsCopy)
        #expect(!model.row(conflict(editIsRemote: false)).mineIsCopy)
        #expect(!model.row(conflict(editIsRemote: nil)).mineIsCopy)
    }
}
// swiftlint:enable file_length type_body_length
