import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// An encrypted diagram, CSV or data file is opened and saved by the editor like a protected note (#1393): the text
/// is decrypted into the memory only and every write is encrypted again.
@MainActor
@Suite(.serialized) struct ProtectedSourceEditorTests {
    private static let word = "SOURCE-MARKER-1393"
    private static let typed = "TYPED-MARKER-1393"

    nonisolated static let sources = [
        "Private/flow.puml", "Private/table.csv", "Private/data.json", "Private/conf.yaml",
    ]

    private func start(_ path: String) async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write(path, "\(Self.word)\n")
        let session = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        return (folder, session)
    }

    private func decrypted(_ folder: TempFolder, _ session: VaultSession, _ path: String) throws -> Data {
        try #require(session.locks.currentSession).decrypt(try fileBytes(folder, path))
    }

    @Test(.timeLimit(.minutes(1)), arguments: sources)
    func anEncryptedSourceOpensAsPlainTextAndIsSavedEncrypted(path: String) async throws {
        let (folder, session) = try await start(path)
        defer { session.stop() }
        let locked = path + ".n62lock"
        #expect(session.root.item(at: locked)?.opensInEditor == true)

        let (note, buffer) = try #require(await openForEditing(session, locked))
        #expect(note.text == "\(Self.word)\n")
        #expect(note.isPlainText)
        buffer.type("\(Self.typed)\n", in: note)
        note.flushNow()
        #expect(!note.isDirty)

        #expect(dataContains(try decrypted(folder, session, locked), Self.typed))
        #expect(!folder.exists(path))
        #expect(filesContaining(Self.typed, below: folder.url).isEmpty)
        #expect(filesContaining(Self.word, below: folder.url).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func lockingClosesTheEditorOfAnEncryptedSourceAndKeepsTheTypedText() async throws {
        let (folder, session) = try await start("Private/table.csv")
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Private/table.csv.n62lock"))
        buffer.type("\(Self.typed)\n", in: note)

        #expect(session.lockNotes())
        #expect(session.openNote == nil)
        #expect(session.note == .locked(path: "Private/table.csv.n62lock"))
        #expect(filesContaining(Self.typed, below: folder.url).isEmpty)

        try await session.locks.unlock(password: "pw")
        #expect(dataContains(try decrypted(folder, session, "Private/table.csv.n62lock"), Self.typed))
    }

    @Test(.timeLimit(.minutes(1)))
    func aLockedVaultShowsAnEncryptedSourceAsLocked() async throws {
        let (_, session) = try await start("Private/data.json")
        defer { session.stop() }
        #expect(session.lockNotes())
        session.select("Private/data.json.n62lock")
        #expect(await eventually { session.note == .locked(path: "Private/data.json.n62lock") })
        #expect(session.openNote == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aDataFileKeepsItsEndWhenItIsSaved() async throws {
        let folder = try TempFolder()
        try folder.write("Private/data.json", "{\"a\": 1}")
        let session = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        defer { session.stop() }
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        let (note, buffer) = try #require(await openForEditing(session, "Private/data.json.n62lock"))
        buffer.load("{\"a\": 2}")
        note.editor.attach(buffer)
        buffer.type(" ", in: note)
        note.flushNow()
        let stored = try decrypted(folder, session, "Private/data.json.n62lock")
        #expect(stored.last != UInt8(ascii: "\n"), "no line end is added to a data file")
    }

    @Test(.timeLimit(.minutes(1)))
    func aChangeFromElsewhereKeepsTheTypedTextInAnEncryptedCopy() async throws {
        let (folder, session) = try await start("Private/table.csv")
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Private/table.csv.n62lock"))
        buffer.type("\(Self.typed)\n", in: note)
        let other = try LockedFile.encrypt(Data("other\n".utf8), to: try session.locks.publicKey())
        try other.write(to: folder.url.appendingPathComponent("Private/table.csv.n62lock"))

        #expect(note.close())
        let copies = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).filter {
            $0.contains("local copy")
        }
        #expect(copies == ["Private/table (local copy).csv.n62lock"])
        #expect(filesContaining(Self.typed, below: folder.url).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theCopyOfAnEncryptedDataFileKeepsItsEmptyLines() async throws {
        let (folder, session) = try await start("Private/conf.yaml")
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Private/conf.yaml.n62lock"))
        buffer.type("key: |+\n  a\n\n\n", in: note)
        let typed = note.editor.text
        let other = try LockedFile.encrypt(Data("other: 1\n".utf8), to: try session.locks.publicKey())
        try other.write(to: folder.url.appendingPathComponent("Private/conf.yaml.n62lock"))

        #expect(note.close())
        let copy = try decrypted(folder, session, "Private/conf (local copy).yaml.n62lock")
        #expect(String(bytes: copy, encoding: .utf8) == typed)
    }

    @Test(.timeLimit(.minutes(1)))
    func removingTheProtectionOfTheFolderKeepsTheTypedTextOfAnOpenSource() async throws {
        let (folder, session) = try await start("Private/data.json")
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Private/data.json.n62lock"))
        buffer.type("\(Self.typed)\n", in: note)

        _ = try await session.unlockFolderPermanently("Private")
        #expect(!folder.exists("Private/data.json.n62lock"))
        #expect(dataContains(try fileBytes(folder, "Private/data.json"), Self.typed))
        #expect(await eventually { session.openNote?.path == "Private/data.json" })
        let copies = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).filter {
            $0.contains("local copy")
        }
        #expect(copies.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func releasingAnOrphanedSourceKeepsTheTypedTextOfItsEditor() async throws {
        let (folder, session) = try await start("Private/data.json")
        defer { session.stop() }
        // An encrypted file that no protected note links to, outside the protected folder.
        try LockedFile.encrypt(Data("{}\n".utf8), to: try session.locks.publicKey())
            .write(to: folder.url.appendingPathComponent("loose.json.n62lock"))
        await session.reload()
        let (note, buffer) = try #require(await openForEditing(session, "loose.json.n62lock"))
        buffer.type("\(Self.typed)\n", in: note)

        let report = try await session.releaseOrphanedAttachments()
        #expect(report.released == ["loose.json"])
        #expect(dataContains(try fileBytes(folder, "loose.json"), Self.typed))
        #expect(await eventually { session.openNote?.path == "loose.json" })
        #expect(!folder.exists("loose.json.n62lock") && !folder.exists("loose (local copy).json"))
    }
}
