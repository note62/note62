import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Settings › Folders and Roles (both apps) and the mode a newly opened note gets (#1146).
@MainActor
@Suite struct FolderRolesModelTests {
    private final class Changes {
        var count = 0
    }

    private func makeModel(_ folder: TempFolder, changes: Changes = Changes()) throws -> FolderRolesModel {
        FolderRolesModel(vault: try Vault.open(at: folder.url)) { changes.count += 1 }
    }

    @Test func choicesAreTheTopLevelFoldersAndTheOneTheRoleHas() throws {
        let folder = try TempFolder()
        try folder.write("Beta/b.md")
        try folder.write("Alpha/Inner/a.md")
        try folder.write("attachments/x.txt")
        let model = try makeModel(folder)
        #expect(model.folders(for: .inbox) == ["Alpha", "Beta"])
        model.set(.folder("Alpha/Inner"), for: .areas)
        #expect(model.folders(for: .areas) == ["Alpha", "Beta", "Alpha/Inner"])
    }

    @Test func savingARoleGoesToTheVaultAndTellsTheSession() throws {
        let folder = try TempFolder()
        try folder.write("Old/a.md")
        let changes = Changes()
        let model = try makeModel(folder, changes: changes)
        #expect(model.choice(for: .archive) == .notAssigned)

        model.set(.folder("Old"), for: .archive)
        #expect(model.choice(for: .archive) == .folder("Old"))
        #expect(try Vault.open(at: folder.url).folderRoles[.archive] == "Old")
        #expect(model.failure == nil)

        model.set(.dontUse, for: .journal)
        #expect(model.choice(for: .journal) == .dontUse)
        model.set(.notAssigned, for: .journal)
        #expect(model.choice(for: .journal) == .notAssigned)
        model.set(.notAssigned, for: .archive)
        #expect(try Vault.open(at: folder.url).folderRoles[.archive] == nil)
        #expect(changes.count == 4)
    }

    @Test func aFolderWithAnotherRoleIsRefused() throws {
        let folder = try TempFolder()
        try folder.write("One/a.md")
        let model = try makeModel(folder)
        model.set(.folder("One"), for: .inbox)
        model.set(.folder("One"), for: .projects)
        #expect(model.failure == String(localized: "That folder already has another role."))
        #expect(model.choice(for: .projects) == .notAssigned)
    }

    @Test func createParaStructureMakesTheFoldersAndTheRoles() throws {
        let folder = try TempFolder()
        let changes = Changes()
        let model = try makeModel(folder, changes: changes)
        model.createParaStructure(names: .english)
        #expect(model.failure == nil)
        for role in FolderRole.allCases {
            #expect(model.choice(for: role) == .folder(ParaFolderNames.english.name(for: role)))
        }
        #expect(model.folders(for: .inbox).contains("Archive"))
        #expect(changes.count == 1)
    }

    @Test func aVaultWhoseSettingsCannotBeWrittenSaysSo() throws {
        let folder = try TempFolder()
        try folder.write("Old/a.md")
        let model = try makeModel(folder)
        let settings = folder.url.appendingPathComponent(".note62", isDirectory: true)
        try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: settings.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: settings.path) }

        model.set(.folder("Old"), for: .archive)
        #expect(model.failure != nil)
        #expect(model.choice(for: .archive) == .notAssigned)

        model.createParaStructure(names: .english)
        #expect(model.failure != nil)
        #expect(model.choice(for: .inbox) == .notAssigned)
    }
}

@Suite struct OpenedNoteModeRuleTests {
    private final class Session {}

    @Test func theChosenModeAppliesAndLastUsedKeepsTheCurrentOne() {
        var rule = OpenedNoteModeRule()
        let session = ObjectIdentifier(Session.self)
        #expect(rule.mode(current: .editor, choice: .preview, session: session, editorRequests: 0) == .preview)
        #expect(rule.mode(current: .split, choice: .lastUsed, session: session, editorRequests: 0) == .split)
    }

    @Test func aNewDailyNoteOpensInTheEditorOnce() {
        var rule = OpenedNoteModeRule()
        let session = ObjectIdentifier(Session.self)
        #expect(rule.mode(current: .preview, choice: .preview, session: session, editorRequests: 1) == .editor)
        #expect(rule.mode(current: .editor, choice: .preview, session: session, editorRequests: 1) == .preview)
    }

    @Test func anotherSessionCountsFromZero() {
        var rule = OpenedNoteModeRule()
        let first = Session()
        let second = Session()
        _ = rule.mode(current: .editor, choice: .preview, session: ObjectIdentifier(first), editorRequests: 2)
        let mode = rule.mode(
            current: .editor, choice: .preview, session: ObjectIdentifier(second), editorRequests: 0)
        #expect(mode == .preview)
    }

    @Test func sideBySideFallsBackToTheEditorWhereThereIsNoRoom() {
        var rule = OpenedNoteModeRule()
        let mode = rule.mode(current: .preview, choice: .split, session: nil, editorRequests: 0)
        #expect(NoteLayoutPolicy.shown(mode, isRegularWidth: false, columnWidth: nil) == .editor)
        #expect(NoteLayoutPolicy.shown(mode, isRegularWidth: true, columnWidth: 500) == .editor)
        #expect(NoteLayoutPolicy.shown(mode, isRegularWidth: true, columnWidth: 800) == .split)
    }
}

/// A note from a template is there to be written in, whatever the default view mode is.
@MainActor
@Suite struct OpeningForEditingTests {
    @Test func theRequestForTheEditorIsMadeOnlyWhenANoteOpens() async throws {
        let folder = try TempFolder()
        try folder.write("Templates/Meeting.md", "agenda\n")
        let session = try await makeSession(folder)
        let model = session.newItemModel(.template("Templates/Meeting.md"))
        model.name = "Monday"
        #expect(await model.createForEditing() != nil)
        #expect(session.editorRequestCount == 1)

        let nothing = await session.openingForEditing { nil }
        #expect(nothing == nil)
        #expect(session.editorRequestCount == 1)
    }
}

/// A tab of the phone that is not on screen only parks the note; it opens when the tab is chosen (#1146).
@MainActor
@Suite struct ParkedEditingNoteTests {
    @Test func theRequestForTheEditorWaitsForAParkedNote() async throws {
        let folder = try TempFolder()
        try folder.write("Templates/Meeting.md", "agenda\n")
        let session = try await makeSession(folder)
        var parked: String?
        let inactive = OpenOwner(isActive: { false }, park: { path, _ in parked = path })
        let model = session.newItemModel(.template("Templates/Meeting.md"))
        model.name = "Monday"
        let opened = session.noteOpenCount
        let created = await OpenOwner.run(inactive) { await model.createForEditing() }
        #expect(created != nil)
        #expect(parked == created)
        #expect(session.noteOpenCount == opened)
        #expect(session.editorRequestCount == 1)
    }
}
