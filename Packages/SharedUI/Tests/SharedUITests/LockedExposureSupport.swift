import Foundation
import IndexKit
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Words that exist only in the locked note of the exposure tests. Each sits in a different place of the note (title,
/// alias, tag, property, heading, body, every kind of task, text typed after unlocking), so a leak through any part
/// of the index shows.
enum Canary {
    static let title = "kanarek-titulek"
    static let alias = "kanarek-alias"
    static let body = "kanarek-telo"
    static let heading = "kanarek-nadpis"
    static let tag = "kanarek-tag"
    static let task = "kanarek-ukol"
    static let taskToday = "kanarek-dnes"
    static let taskOverdue = "kanarek-zpozdeny"
    static let taskUndated = "kanarek-bezdatumu"
    static let taskDone = "kanarek-hotovo"
    static let property = "kanarek-vlastnost"
    static let typed = "kanarek-psano"
    static let all = [
        title, alias, body, heading, tag, task, taskToday, taskOverdue, taskUndated, taskDone, property, typed,
    ]

    /// What every tokenizer finds in all of them.
    static let stem = "kanarek"

    /// The day the task views of the tests are relative to (the tools take it as an argument or from their clock).
    static let today = "2026-12-20"
    /// The same day as a date (noon UTC), for the clock of the agent's tools.
    static let todayDate = Date(timeIntervalSince1970: 1_797_768_000)

    static let note = """
        ---
        title: Tajny plan \(title)
        aliases: [\(alias)]
        tags: [\(tag)]
        druh: \(property)
        ---
        # \(heading)

        \(body) a odkaz na [[Public]]

        - [ ] \(task) @2026-12-24 #\(tag)
        - [ ] \(taskToday) @\(today)
        - [ ] \(taskOverdue) @2026-12-01
        - [ ] \(taskUndated) #\(tag)
        - [x] \(taskDone) done:\(today)

        """

    /// The public note has a task for every view, so that a view that answers with an error or with nothing shows.
    static let publicNote = """
        # Public

        See [[Secret]]. Nothing special here.

        - [ ] public upcoming @2026-12-24
        - [ ] public today @\(today)
        - [ ] public overdue @2026-12-01
        - [ ] public undated
        - [ ] public tagged #publictag
        - [@] public started
        - [x] public done done:\(today)

        """

    static func leaks(in text: String) -> [String] {
        let folded = text.lowercased()
        return all.filter { folded.contains($0) } + (folded.contains(stem) ? [stem] : [])
    }
}

/// A vault whose only secret note was locked by the app, with the pieces the tools of the agent and of MCP run on.
@MainActor
struct ExposedVault {
    let folder: TempFolder
    let indexFolder: URL
    let session: VaultSession

    static let password = "heslo-pro-test"

    /// - Parameter unlocked: the session is unlocked and the locked note is open in the editor, with more text typed
    ///   into it (the plain text of a locked note is in memory then).
    init(unlocked: Bool) async throws {
        folder = try TempFolder()
        try folder.write("Secret.md", Canary.note)
        try folder.write("Public.md", Canary.publicNote)
        indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        session = try await makeLockSession(folder, services: lockServices(), indexed: true, indexFolder: indexFolder)
        let index = try #require(session.index)
        // Sanity: before the lock the note is found, so an empty result later means something.
        #expect(try await index.search(Canary.stem).count == 1)
        let tasksBefore = try await index.allTasks().map(\.task.source).joined(separator: "\n")
        for word in [Canary.task, Canary.taskToday, Canary.taskOverdue, Canary.taskUndated, Canary.taskDone] {
            #expect(tasksBefore.contains(word), "before the lock the task \(word) is in the index")
        }
        _ = try await session.locks.setUp(password: Self.password, withRecovery: false)
        try await session.lockNote("Secret.md")
        let lockedBytes = try fileBytes(folder, "Secret.md.n62lock")

        let session = session
        #expect(await eventuallyQuery { (try? await index.search(Canary.stem).isEmpty) == true })
        #expect(await eventually { session.scrubCount >= 1 && !session.scrubRunning })
        if unlocked {
            try await session.locks.unlock(password: Self.password)
            session.open("Secret.md.n62lock")
            #expect(await eventually { session.openNote?.path == "Secret.md.n62lock" })
            let note = try #require(session.openNote)
            let buffer = FakeBuffer()
            note.editor.attach(buffer)
            buffer.type("\n\(Canary.typed)\n", in: note)
            note.saveNow()
            #expect(await eventually { note.status == .saved })
            // The note is saved encrypted again: this is the file as the tools see it.
            #expect(await eventually { (try? fileBytes(folder, "Secret.md.n62lock")) != lockedBytes })
        }
    }

    /// The file of the locked note as it is on the disk now.
    func lockedFile() throws -> Data { try fileBytes(folder, "Secret.md.n62lock") }

    var vault: Vault { session.vault }
    var index: VaultIndex { session.index! }

    func stop() { session.stop() }
}
