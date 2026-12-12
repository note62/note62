import Foundation
import IndexKit
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Words that exist only in the locked note of the exposure tests. Each sits in a different place of the note (body,
/// heading, tag, task, property, text typed after unlocking), so a leak through any part of the index shows.
enum Canary {
    static let body = "kanarek-telo"
    static let heading = "kanarek-nadpis"
    static let tag = "kanarek-tag"
    static let task = "kanarek-ukol"
    static let property = "kanarek-vlastnost"
    static let typed = "kanarek-psano"
    static let all = [body, heading, tag, task, property, typed]

    /// What every tokenizer finds in all of them.
    static let stem = "kanarek"

    static let note = """
        ---
        title: Tajny plan
        tags: [\(tag)]
        druh: \(property)
        ---
        # \(heading)

        \(body) a odkaz na [[Public]]

        - [ ] \(task) @2026-12-24 #\(tag)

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
        try folder.write(
            "Public.md", "# Public\n\nSee [[Secret]]. Nothing special here.\n\n- [ ] public task @2026-12-24\n")
        indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        session = try await makeLockSession(folder, services: lockServices(), indexed: true, indexFolder: indexFolder)
        let index = try #require(session.index)
        // Sanity: before the lock the note is found, so an empty result later means something.
        #expect(try await index.search(Canary.stem).count == 1)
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
