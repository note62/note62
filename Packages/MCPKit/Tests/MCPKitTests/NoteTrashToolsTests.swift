import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// A value that a serializer of a test changes while a call waits.
final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

/// `archive_note`, `list_trash`, `restore_from_trash` and `empty_trash` (docs/08, #681 part 2), and the rule that no tool
/// deletes for good except `empty_trash`.
@Suite(.serialized, .timeLimit(.minutes(1))) struct NoteTrashToolsTests {
    private static let servis = "Projects/Kolo/Servis kola.md"

    private func archiveEnv() async throws -> WriteEnv {
        let env = try await WriteEnv(prepare: { root in
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Archiv", isDirectory: true), withIntermediateDirectories: true)
        })
        try env.env.vault.setFolderRole(.archive, to: "Archiv")
        return env
    }

    // MARK: archive_note

    @Test func archivesANoteIntoTheArchiveFolderAndFixesTheLinks() async throws {
        let env = try await archiveEnv()
        let daily = "Daily/2026/2026-12-10.md"
        #expect(try env.text(daily).contains("[[Servis kola]]"))
        let result = await env.call("archive_note", ["path": .string(Self.servis)])
        #expect(!result.isError, "\(result.text)")
        #expect(!env.exists(Self.servis))
        #expect(env.exists("Archiv/Servis kola.md"))
        #expect(result.data?["path"]?.stringValue == "Archiv/Servis kola.md")
        let entry = try #require(env.audit.entries.last)
        #expect(entry.tool == "archive_note" && entry.outcome == .applied)
    }

    @Test func archiveNeedsAFolderWithTheRole() async throws {
        let env = try await WriteEnv()
        let result = await env.call("archive_note", ["path": .string(Self.servis)])
        #expect(result.isError)
        #expect(result.text.contains("no archive folder"), "\(result.text)")
        #expect(env.exists(Self.servis))
    }

    @Test func archiveRefusesWhatIsInTheArchiveAndWhatWouldBeReplaced() async throws {
        let env = try await archiveEnv()
        try Data("x\n".utf8).write(to: env.root.appendingPathComponent("Archiv/Stara.md"))
        let inside = await env.call("archive_note", ["path": "Archiv/Stara.md"])
        #expect(inside.isError && inside.text.contains("archive already"), "\(inside.text)")
        try Data("y\n".utf8).write(to: env.root.appendingPathComponent("Stara.md"))
        let taken = await env.call("archive_note", ["path": "Stara.md"])
        #expect(taken.isError)
        #expect(try env.text("Stara.md") == "y\n" && (try env.text("Archiv/Stara.md")) == "x\n")
    }

    // MARK: trash tools

    @Test func listsAndRestoresATrashedNote() async throws {
        let env = try await WriteEnv()
        let before = try env.text(Self.servis)
        let deleted = await env.call("delete_note", ["path": .string(Self.servis)])
        #expect(!deleted.isError, "\(deleted.text)")
        let listed = await env.call("list_trash")
        let items = try #require(listed.data?["items"]?.arrayValue)
        let item = try #require(items.first { $0["originalPath"]?.stringValue == Self.servis })
        let trashPath = try #require(item["path"]?.stringValue)
        let restored = await env.call("restore_from_trash", ["path": .string(trashPath)])
        #expect(!restored.isError, "\(restored.text)")
        #expect(try env.text(Self.servis) == before)
        #expect(env.audit.entries.last?.tool == "restore_from_trash")
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func aRestoreNeverReplacesWhatIsAtTheOldPlace() async throws {
        let env = try await WriteEnv()
        let deleted = await env.call("delete_note", ["path": .string(Self.servis)])
        #expect(!deleted.isError)
        try Data("nové\n".utf8).write(to: env.root.appendingPathComponent(Self.servis))
        let trashPath = try #require(try env.env.vault.listTrash().first?.path)
        let restored = await env.call("restore_from_trash", ["path": .string(trashPath)])
        #expect(!restored.isError, "\(restored.text)")
        #expect(try env.text(Self.servis) == "nové\n")
        #expect(restored.data?["restoredTo"]?.stringValue == "Projects/Kolo/Servis kola (obnoveno).md")
        #expect(env.exists("Projects/Kolo/Servis kola (obnoveno).md"))
    }

    @Test func theTrashShowsNothingOfLockedNotesAndHiddenFolders() async throws {
        let env = try await WriteEnv(prepare: { root in
            let trash = root.appendingPathComponent(".trash/Resources", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try Data("skryté\n".utf8).write(to: trash.appendingPathComponent("Skryta.md"))
            try Data("zamčeno".utf8).write(to: root.appendingPathComponent(".trash/Tajna.md.n62lock"))
            try Data("vidět\n".utf8).write(to: root.appendingPathComponent(".trash/Videt.md"))
        })
        let listed = await env.call("list_trash")
        let originals = (listed.data?["items"]?.arrayValue ?? []).compactMap { $0["originalPath"]?.stringValue }
        #expect(originals == ["Videt.md"])
        #expect(listed.data?["notShown"]?.intValue == 2)
        for hidden in [".trash/Resources/Skryta.md", ".trash/Tajna.md.n62lock"] {
            let result = await env.call("restore_from_trash", ["path": .string(hidden)])
            #expect(result.isError, "\(hidden)")
        }
        let outside = await env.call("restore_from_trash", ["path": .string(Self.servis)])
        #expect(outside.isError)
    }

    @Test func emptyTrashNeedsAConfirmationAndKeepsWhatAgentsCannotSee() async throws {
        let env = try await WriteEnv(prepare: { root in
            let trash = root.appendingPathComponent(".trash/Resources", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
            try Data("skryté\n".utf8).write(to: trash.appendingPathComponent("Skryta.md"))
            try Data("zamčeno".utf8).write(to: root.appendingPathComponent(".trash/Tajna.md.n62lock"))
        })
        let deleted = await env.call("delete_note", ["path": .string(Self.servis)])
        #expect(!deleted.isError)

        let unconfirmed = await env.call("empty_trash", ["confirm": false])
        #expect(unconfirmed.isError)
        let missing = await env.call("empty_trash")
        #expect(missing.isError)
        #expect(try env.env.vault.listTrash().count == 3)

        let result = await env.call("empty_trash", ["confirm": true])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["deleted"]?.intValue == 1)
        #expect(result.data?["kept"]?.intValue == 2)
        let left = try env.env.vault.listTrash().map(\.path).sorted()
        #expect(left == [".trash/Resources/Skryta.md", ".trash/Tajna.md.n62lock"])
        #expect(env.audit.entries.last?.tool == "empty_trash")
    }

    /// A serializer that does something just before the work, like another writer who was ahead in the queue.
    private struct BeforeWork: WriteSerializer {
        let act: @Sendable () -> Void
        func exclusively<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
            act()
            return try work()
        }
    }

    @Test func emptyTrashDecidesAgainWhenItsTurnComes() async throws {
        let root = Locked<URL?>(nil)
        let env = try await WriteEnv(
            serializer: BeforeWork {
                // A locked note of the same name appears while the call waited (armed after the delete).
                guard let url = root.value else { return }
                try? Data("zamčeno".utf8).write(to: url.appendingPathComponent("Projects/Kolo/Servis kola.md.n62lock"))
            })
        #expect(!(await env.call("delete_note", ["path": .string(Self.servis)])).isError)
        root.value = env.root
        let result = await env.call("empty_trash", ["confirm": true])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["deleted"]?.intValue == 0)
        #expect(try env.env.vault.listTrash().count == 1)
    }

    @Test func aCancelledCallChangesNothingInTheTrash() async throws {
        let cancelling = Locked(false)
        let env = try await WriteEnv(
            serializer: BeforeWork {
                if cancelling.value { withUnsafeCurrentTask { $0?.cancel() } }
            })
        #expect(!(await env.call("delete_note", ["path": .string(Self.servis)])).isError)
        let trashPath = try #require(try env.env.vault.listTrash().first?.path)
        cancelling.value = true
        _ = await env.call("empty_trash", ["confirm": true])
        _ = await env.call("restore_from_trash", ["path": .string(trashPath)])
        #expect(try env.env.vault.listTrash().count == 1)
        #expect(!env.exists(Self.servis))
    }

    @Test func restoreSkipsANameThatDiffersOnlyInCase() async throws {
        let env = try await WriteEnv()
        #expect(!(await env.call("delete_note", ["path": .string(Self.servis)])).isError)
        let trashPath = try #require(try env.env.vault.listTrash().first?.path)
        try Data("jiné\n".utf8).write(to: env.root.appendingPathComponent("Projects/Kolo/servis KOLA.md"))
        let result = await env.call("restore_from_trash", ["path": .string(trashPath)])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["restoredTo"]?.stringValue == "Projects/Kolo/Servis kola (obnoveno).md")
    }

    @Test func theTrashListContinuesWithACursor() async throws {
        let env = try await WriteEnv()
        for name in ["A", "B", "C"] {
            try Data("\(name)\n".utf8).write(to: env.root.appendingPathComponent("\(name).md"))
            #expect(!(await env.call("delete_note", ["path": .string("\(name).md")])).isError)
        }
        let first = await env.call("list_trash", ["limit": 2])
        #expect(first.data?["items"]?.arrayValue?.count == 2)
        let cursor = try #require(first.data?["nextCursor"]?.stringValue)
        let second = await env.call("list_trash", ["limit": 2, "cursor": .string(cursor)])
        #expect(second.data?["items"]?.arrayValue?.count == 1)
        #expect(second.data?["nextCursor"] == nil)
    }

    @Test func aProposingTokenCannotEmptyTheTrash() async throws {
        let env = try await WriteEnv(proposals: true)
        let result = await env.call("empty_trash", ["confirm": true])
        #expect(result.isError)
    }

    // MARK: Nothing deletes for good

    @Test func deletingToolsOnlyMoveToTheTrash() async throws {
        let env = try await WriteEnv()
        let note = try Data(contentsOf: env.root.appendingPathComponent(Self.servis))
        let unused = "attachments/Nepouzita-2026-10-01-0800.png"
        let image = try Data(contentsOf: env.root.appendingPathComponent(unused))
        #expect(!(await env.call("delete_note", ["path": .string(Self.servis)])).isError)
        #expect(!(await env.call("delete_file", ["path": .string(unused)])).isError)
        let kept = try env.env.vault.listTrash()
        let noteCopy = try #require(kept.first { $0.path.hasSuffix("Servis kola.md") })
        let imageCopy = try #require(kept.first { $0.path.hasSuffix("Nepouzita-2026-10-01-0800.png") })
        #expect(try Data(contentsOf: env.root.appendingPathComponent(noteCopy.path)) == note)
        #expect(try Data(contentsOf: env.root.appendingPathComponent(imageCopy.path)) == image)
    }

    @Test func theInstructionsPreferArchivingToDeleting() {
        let text = VaultInstructions.serverInstructions(writable: true, rules: nil)
        #expect(text.contains("archive_note") && text.contains("rather than deleting"))
        #expect(!VaultInstructions.serverInstructions(writable: false, rules: nil).contains("archive_note"))
    }

    @Test func noCodeOfTheServerRemovesFilesExceptThroughTheTrashOfTheVault() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MCPKit")
        let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var checked = 0
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            checked += 1
            for call in ["removeItem(", "unlink(", "trashItem(", "removeFile("] {
                #expect(!text.contains(call), "\(file.lastPathComponent) calls \(call)")
            }
        }
        #expect(checked > 10)
    }
}
