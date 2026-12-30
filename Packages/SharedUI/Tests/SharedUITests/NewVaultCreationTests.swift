import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Creating a new vault off the main thread, as the iPhone and iPad dialog does it (#1203).
@MainActor
struct NewVaultCreationTests {
    private let bookmarks = BookmarkService(
        make: { Data($0.path.utf8) },
        resolve: { (URL(filePath: String(bytes: $0, encoding: .utf8) ?? "", directoryHint: .isDirectory), false) })

    private func model(in folder: TempFolder, name: String = "Work") -> NewVaultModel {
        let model = NewVaultModel(location: folder.url, fileSystem: .coordinated)
        model.name = name
        return model
    }

    private func isFolder(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }

    @Test func createsTheFolderInTheLocation() async throws {
        let place = try TempFolder()
        let model = model(in: place, name: " Work ")
        model.createsPara = true
        let request = await model.submitInBackground(bookmarks: bookmarks)
        #expect(request?.folder.path == place.url.appendingPathComponent("Work").path)
        #expect(request?.isNew == true)
        #expect(request?.createsPara == true)
        #expect(isFolder(place.url.appendingPathComponent("Work")))
        #expect(!model.isSubmitting)
    }

    @Test func theRequestPointsWhereTheBookmarkOfTheNewFolderLeads() async throws {
        let place = try TempFolder()
        let elsewhere = URL(filePath: "/Resolved/Work", directoryHint: .isDirectory)
        let service = BookmarkService(make: { _ in Data() }, resolve: { _ in (elsewhere, false) })
        let request = await model(in: place).submitInBackground(bookmarks: service)
        #expect(request?.folder == elsewhere)
    }

    @Test func anExistingFolderAsksAndIsOpenedAsItIs() async throws {
        let place = try TempFolder()
        try place.write("Work/a.md", "kept\n")
        let model = model(in: place)
        model.createsPara = true
        #expect(await model.submitInBackground(bookmarks: bookmarks) == nil)
        #expect(model.existing != nil)
        let request = await model.openExistingInBackground(bookmarks: bookmarks)
        #expect(request?.isNew == false)
        #expect(request?.createsPara == false)
        #expect(try String(contentsOf: place.url.appendingPathComponent("Work/a.md"), encoding: .utf8) == "kept\n")
    }

    @Test func aFileOfTheSameNameIsAnError() async throws {
        let place = try TempFolder()
        try place.write("Work", "a file\n")
        let model = model(in: place)
        #expect(await model.submitInBackground(bookmarks: bookmarks) == nil)
        #expect(model.failure != nil)
        #expect(model.name == "Work")
        #expect(try String(contentsOf: place.url.appendingPathComponent("Work"), encoding: .utf8) == "a file\n")
    }

    @Test func aFileOnlyInTheCloudCountsAsExisting() async throws {
        let place = try TempFolder()
        try place.write(CloudPlaceholder.name(for: "Work"), "")
        let model = model(in: place)
        #expect(await model.submitInBackground(bookmarks: bookmarks) == nil)
        #expect(model.failure != nil)
        #expect(!FileManager.default.fileExists(atPath: place.url.appendingPathComponent("Work").path))
    }

    @Test func aFailureIsShownAndTheNameStays() async throws {
        let place = try TempFolder()
        let model = NewVaultModel(
            location: place.url.appendingPathComponent("gone", isDirectory: true), fileSystem: .coordinated)
        model.name = "Work"
        #expect(await model.submitInBackground(bookmarks: bookmarks) == nil)
        #expect(model.failure != nil)
        #expect(model.name == "Work")
        #expect(model.canCreate)
    }

    @Test func aCancelledAttemptOpensNothing() async throws {
        let place = try TempFolder()
        let model = model(in: place)
        let task = Task { await model.submitInBackground(bookmarks: bookmarks) }
        task.cancel()
        #expect(await task.value == nil)
    }

    private func appModel() -> AppModel {
        AppModel(
            store: InMemoryVaultStore(), bookmarks: bookmarks,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "hello\n") })
    }

    @Test func aNewVaultIsOpenedWithTheWelcomeNoteAndPara() async throws {
        let place = try TempFolder()
        let model = model(in: place)
        model.createsPara = true
        let request = try #require(await model.submitInBackground(bookmarks: bookmarks))
        let app = appModel()
        await app.open(newVault: request, in: model.location)
        let session = try #require(app.session)
        defer { session.stop() }
        let root = session.vault.rootURL
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Welcome.md").path))
        for role in FolderRole.allCases {
            guard let name = ParaFolderNames.forApp.name(for: role) else { continue }
            #expect(isFolder(root.appendingPathComponent(name)))
        }
    }

    @Test func anExistingFolderGetsNeitherWelcomeNoteNorPara() async throws {
        let place = try TempFolder()
        try place.write("Work/a.txt", "kept\n")
        let model = model(in: place)
        model.createsPara = true
        _ = await model.submitInBackground(bookmarks: bookmarks)
        let request = try #require(await model.openExistingInBackground(bookmarks: bookmarks))
        let app = appModel()
        await app.open(newVault: request, in: model.location)
        let session = try #require(app.session)
        defer { session.stop() }
        let entries = try FileManager.default.contentsOfDirectory(atPath: session.vault.rootURL.path)
        #expect(entries.filter { !$0.hasPrefix(".") } == ["a.txt"])
    }
}
