import Foundation
import IconKit
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The folders the app does something with have their own icon, and the archive is dimmed (#1536). The role, the
/// setting or the mark of a journal decides, never the name.
@MainActor
@Suite struct FolderIconTests {
    /// The roles are on folders of other names, and the folders with the usual names have none.
    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        for path in [
            "Příchozí/Idea.md", "Příchozí/Archive/Old idea.md", "Sklad/2025/Trip.md", "Sklad/Inbox/Note.md",
            "Dny/2026-12-30.md", "Dny/2025/2025-12-30.md", "Forms/Person.md", "Forms/Work/Weekly.md",
            "Inbox/Post.md", "Archive/Text.md", "Templates/Text.md", "Work/Garden/Plan.md", "Areas/Home.md",
            "Books/List.md",
        ] {
            try folder.write(path, "Text.\n")
        }
        try folder.write("Work/attachments/plan.png", "png")
        return folder
    }

    private func setRoles(_ session: VaultSession) throws {
        try session.vault.setFolderRole(.inbox, to: "Příchozí")
        try session.vault.setFolderRole(.archive, to: "Sklad")
        try session.vault.setFolderRole(.journal, to: "Dny")
        try session.vault.setFolderRole(.projects, to: "Work")
        try session.vault.setFolderRole(.areas, to: "Areas")
        try session.vault.setFolderRole(.resources, to: "Books")
        session.folderRolesDidChange()
        try session.setTemplatesFolder("Forms")
    }

    /// The folders of the tree that have an icon of their own, by the icon the tree shows.
    private func special(_ session: VaultSession) -> [String: AppIcon] {
        var found: [String: AppIcon] = [:]
        for path in session.allFolders {
            guard let item = session.root.item(at: path) else { continue }
            let icon = session.noteIcon(of: item)
            #expect(session.folderIcon(atPath: path) == icon, "a picker shows what the tree shows: \(path)")
            if icon != .folder { found[path] = icon }
        }
        return found
    }

    private func dimmed(_ session: VaultSession) -> [String] {
        let style = session.folderStyle(AppearanceSettings())
        return session.allFolders.filter { style.isDimmed($0) }.sorted()
    }

    @Test func theRoleDecidesNotTheName() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        try setRoles(session)
        #expect(
            special(session) == [
                "Příchozí": .inbox, "Sklad": .archive, "Dny": .dailyNotes, "Forms": .template,
                "Work/attachments": .attachment,
            ])
        #expect(dimmed(session) == ["Sklad", "Sklad/2025", "Sklad/Inbox"])
        // The file system may give the name decomposed.
        #expect(session.folderIcon(atPath: "Příchozí".decomposedStringWithCanonicalMapping) == .inbox)
        #expect(session.folderIcon(atPath: "") == .folder, "the vault itself is no special folder")
    }

    @Test func aChangeOfARoleShowsAtOnce() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        try setRoles(session)
        // As the settings do it.
        let model = FolderRolesModel(vault: session.vault) { session.folderRolesDidChange() }
        model.set(.folder("Archive"), for: .archive)
        model.set(.notAssigned, for: .inbox)
        model.set(.dontUse, for: .journal)
        try session.setTemplatesFolder("Templates")
        #expect(
            special(session) == ["Archive": .archive, "Templates": .template, "Work/attachments": .attachment])
        #expect(dimmed(session) == ["Archive"])
        model.set(.notAssigned, for: .archive)
        #expect(dimmed(session).isEmpty)
    }

    @Test func aRoleWrittenByAnotherDeviceShows() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        try setRoles(session)
        let file = folder.url.appendingPathComponent(".note62/vault.json")
        let text = try String(contentsOf: file, encoding: .utf8)
        try text.replacingOccurrences(of: "\"Sklad\"", with: "\"Archive\"").write(
            to: file, atomically: true, encoding: .utf8)
        #expect(await eventually { session.folderIcon(atPath: "Archive") == .archive })
        #expect(session.folderIcon(atPath: "Sklad") == .folder)
    }

    @Test func aRenamedOrMovedFolderKeepsItsIcon() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        try setRoles(session)
        let journal = try await session.createJournal(named: "Diary", settings: JournalSettings(path: ""))
        for (path, name) in [("Sklad", "Depot"), (journal, "Letters")] {
            let rename = try #require(session.renameModel(for: path))
            rename.name = name
            await rename.submit()
        }
        _ = await session.moveItems(["Příchozí"], into: "Books")
        #expect(
            special(session) == [
                "Depot": .archive, "Journals": .journal, "Journals/Letters": .journal, "Books/Příchozí": .inbox,
                "Dny": .dailyNotes, "Forms": .template, "Work/attachments": .attachment,
            ])
        #expect(dimmed(session) == ["Depot", "Depot/2025", "Depot/Inbox"])
        // A new folder of the old name is an ordinary one.
        _ = try await session.makeFolder(named: "Sklad")
        _ = try await session.makeFolder(named: "Diary", in: "Journals")
        #expect(session.folderIcon(atPath: "Sklad") == .folder)
        #expect(session.folderIcon(atPath: "Journals/Diary") == .folder)
    }

    @Test func theMarkMakesAJournal() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        let path = try await session.createJournal(named: "Diary", settings: JournalSettings(path: ""))
        try folder.write("Journals/Diary/2026/2026-12-30.md", "Text.\n")
        await session.reload()
        #expect(session.folderIcon(atPath: path) == .journal)
        #expect(session.folderIcon(atPath: "Journals/Diary/2026") == .folder, "a subfolder is an ordinary folder")

        // A mark of another device: nothing in the vault itself changes.
        try JournalStore(vault: session.vault).create(JournalSettings(path: "Books"), forbidding: [])
        #expect(await eventually { session.folderIcon(atPath: "Books") == .journal })
        try JournalStore(vault: session.vault).remove("Books")
        #expect(await eventually { session.folderIcon(atPath: "Books") == .folder })

        // The lock is beside the icon, the icon does not take its place.
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder(path)
        #expect(session.isInLockedFolder(path))
        #expect(session.folderIcon(atPath: path) == .journal)
    }

    @Test func theIconsAreThereWhenTheVaultOpens() async throws {
        let folder = try vaultFolder()
        let vault = try Vault.open(at: folder.url)
        try vault.setFolderRole(.archive, to: "Sklad")
        try JournalStore(vault: vault).create(JournalSettings(path: "Books"), forbidding: [])
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        #expect(session.folderIcon(atPath: "Sklad") == .archive)
        #expect(session.folderIcon(atPath: "Books") == .journal)
    }

    @Test func aJournalInTheTrashAndBackShows() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        let path = try await session.createJournal(named: "Diary", settings: JournalSettings(path: ""))
        try folder.write("Journals/Diary/2026-12-30.md", "Text.\n")
        await session.reload()
        _ = try await session.moveToTrash(path)
        try await session.restoreLastTrashed()
        #expect(await eventually { session.folderIcon(atPath: path) == .journal })
    }
}
