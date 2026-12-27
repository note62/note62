import Foundation
import Testing

@testable import SharedUI

/// The time of the bar, which the test ends itself.
@MainActor
private final class BarClock {
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func attach(to session: VaultSession) {
        session.items.undoBar.wait = { _ in
            await withCheckedContinuation { self.waiting.append($0) }
        }
    }

    /// The time of the bar that is on screen is over; nothing happens when no time runs.
    func elapse(_ session: VaultSession) async {
        guard let timer = session.items.undoBar.timer else { return }
        var isOver = false
        Task {
            await timer.value
            isOver = true
        }
        while !isOver {
            let ended = waiting
            waiting = []
            ended.forEach { $0.resume() }
            await Task.yield()
        }
    }
}

@MainActor
@Suite struct UndoBarTests {
    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n")
        try folder.write("Kitchen.md", "# Kitchen\n")
        try folder.write("Inbox.md", "See [[Garden]].\n")
        return folder
    }

    private func session(_ folder: TempFolder, clock: BarClock) async throws -> VaultSession {
        let session = try await makeIndexedSession(folder)
        clock.attach(to: session)
        return session
    }

    private func open(_ path: String, in session: VaultSession) async throws {
        session.open(path)
        for _ in 0..<500 where session.openNote?.path != path {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(session.openNote?.path == path)
    }

    private func rename(_ path: String, to name: String, in session: VaultSession) async throws {
        let preview = try await session.planRefactor(.rename(path: path, name: name))
        _ = try await session.applyRefactor(preview)
    }

    // MARK: After a rename or a move

    @Test func theBarOfARenameGoesAfterEightSecondsAndTheUndoStays() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        try await rename("Garden.md", to: "Orchard", in: session)
        #expect(session.showsRefactorBar)
        #expect(UndoBarVisibility.duration == .seconds(8))

        await clock.elapse(session)
        #expect(!session.showsRefactorBar)
        #expect(session.latestUndo == .refactor)
        #expect(await session.undoLatest() == nil)
        #expect(folder.exists("Garden.md"))
    }

    @Test func theBarGoesAtOnceWhenAnotherNoteIsOpened() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        try await open("Garden.md", in: session)
        try await rename("Garden.md", to: "Orchard", in: session)

        try await open("Kitchen.md", in: session)
        #expect(!session.showsRefactorBar)
        #expect(session.lastRefactor != nil)
        #expect(await session.undoLatest() == nil)
        #expect(folder.exists("Garden.md"))
    }

    @Test func theNewPathOfTheOpenNoteIsNotAnotherNote() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        try await open("Garden.md", in: session)
        try await rename("Garden.md", to: "Orchard", in: session)
        for _ in 0..<500 where session.openNote?.path != "Orchard.md" {
            try await Task.sleep(for: .milliseconds(10))
        }
        await session.reload()
        #expect(session.openNote?.path == "Orchard.md")
        #expect(session.showsRefactorBar)
        // The note shown once more under its new name is the same one.
        session.open("Orchard.md")
        #expect(session.showsRefactorBar)
    }

    @Test func aNewRenameShowsTheBarAgainWithANewTime() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        try await rename("Garden.md", to: "Orchard", in: session)
        await clock.elapse(session)
        try await rename("Kitchen.md", to: "Pantry", in: session)
        #expect(session.showsRefactorBar)
        await clock.elapse(session)
        #expect(!session.showsRefactorBar)
    }

    @Test func theBarWaitsWhileThePointerOrVoiceOverIsOnIt() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        try await rename("Garden.md", to: "Orchard", in: session)
        session.holdUndoBar(.pointer, true)
        session.holdUndoBar(.voiceOver(1), true)
        await clock.elapse(session)
        #expect(session.showsRefactorBar)
        session.holdUndoBar(.pointer, false)
        await clock.elapse(session)
        #expect(session.showsRefactorBar)
        session.holdUndoBar(.voiceOver(1), false)
        #expect(session.showsRefactorBar)
        await clock.elapse(session)
        #expect(!session.showsRefactorBar)
    }

    @Test func aNewChangeUnderThePointerKeepsTheBarWaiting() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        try await rename("Garden.md", to: "Orchard", in: session)
        session.holdUndoBar(.pointer, true)
        try await rename("Kitchen.md", to: "Pantry", in: session)
        await clock.elapse(session)
        #expect(session.showsRefactorBar)
        session.holdUndoBar(.pointer, false)
        await clock.elapse(session)
        #expect(!session.showsRefactorBar)
    }

    // MARK: After a move to the trash

    @Test func theBarOfTheTrashGoesAfterItsTimeAndTheUndoStays() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        _ = try await session.moveToTrash("Kitchen.md")
        #expect(session.showsTrashBar)
        await clock.elapse(session)
        #expect(!session.showsTrashBar)
        #expect(session.latestUndo == .trash)
        try await session.restoreLastTrashed()
        #expect(folder.exists("Kitchen.md"))
    }

    @Test func deletingTheOpenNoteKeepsItsBar() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        try await open("Garden.md", in: session)
        session.open("Kitchen.md", inNewTab: true)
        for _ in 0..<500 where session.openNote?.path != "Kitchen.md" {
            try await Task.sleep(for: .milliseconds(10))
        }
        // The tab that takes its place opens another note by itself.
        _ = try await session.moveToTrash("Kitchen.md")
        await session.reload()
        #expect(session.showsTrashBar)

        // The person opening a note hides it.
        try await open("Inbox.md", in: session)
        #expect(!session.showsTrashBar)
        #expect(session.latestUndo == .trash)
        try await session.restoreLastTrashed()
        #expect(folder.exists("Kitchen.md"))
    }

    @Test func aSelectionThatGoesToTheTrashHasTheSameBar() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        try await open("Garden.md", in: session)
        _ = await session.moveItemsToTrash(["Garden.md", "Kitchen.md"])
        #expect(session.showsTrashBar)
        await clock.elapse(session)
        #expect(!session.showsTrashBar)
        #expect(session.lastTrashed != nil)
    }

    @Test func theUndoOfTheTrashWorksLongAfterItsBar() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("Kitchen.md")
        await clock.elapse(session)
        // Nothing but a newer change ends the offer: work in other notes does not.
        try await open("Garden.md", in: session)
        try await open("Inbox.md", in: session)
        await session.reload()
        #expect(session.lastTrashed == trashed)
        #expect(await session.undoLatest() == nil)
        #expect(folder.exists("Kitchen.md"))
    }

    @Test func aNewerChangeReplacesTheUndoOfTheTrash() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        _ = try await session.moveToTrash("Kitchen.md")
        try await rename("Garden.md", to: "Orchard", in: session)
        #expect(session.latestUndo == .refactor)
        #expect(session.lastTrashed == nil)
        let trashed = try await session.moveToTrash("Inbox.md")
        #expect(session.lastTrashed == trashed)
        #expect(session.lastRefactor == nil)
    }

    @Test func anItemThatLeftTheTrashIsNotTakenBack() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("Kitchen.md")
        await clock.elapse(session)
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent(trashed.trashPath))
        #expect(await session.undoLatest() != nil)
        #expect(!folder.exists("Kitchen.md"))
        #expect(session.latestUndo == nil)
    }

    @Test func anotherItemUnderTheSameNameInTheTrashIsNotTakenBack() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("Kitchen.md")
        // The trash was emptied elsewhere and a newer note of the same name went there.
        try FileManager.default.moveItem(
            at: folder.url.appendingPathComponent(trashed.trashPath),
            to: folder.url.appendingPathComponent("Elsewhere.md"))
        try folder.write(trashed.trashPath, "Another kitchen.\n")
        #expect(await session.undoLatest() != nil)
        #expect(!folder.exists("Kitchen.md"))
        #expect(folder.exists(trashed.trashPath))
    }

    @Test func aLateUndoDoesNotReplaceWhatTookThePlace() async throws {
        let folder = try vaultFolder()
        let clock = BarClock()
        let session = try await session(folder, clock: clock)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("Kitchen.md")
        await clock.elapse(session)
        try folder.write("Kitchen.md", "A new one.\n")
        #expect(await session.undoLatest() != nil)
        let kept = try String(contentsOf: folder.url.appendingPathComponent("Kitchen.md"), encoding: .utf8)
        #expect(kept == "A new one.\n")
        #expect(folder.exists(trashed.trashPath))
    }
}
