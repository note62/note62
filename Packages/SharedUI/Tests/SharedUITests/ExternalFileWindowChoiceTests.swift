import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// Which window takes a file that Finder opens (#801): never a new one while a window exists.
@MainActor
@Suite struct ExternalFileWindowChoiceTests {
    private func makeModel() -> AppModel {
        AppModel(
            store: InMemoryVaultStore(), bookmarks: FakeBookmarks().service,
            welcomeNote: { WelcomeNote(fileName: "Welcome.md", text: "# Welcome\n") },
            watcherBackend: .polling(interval: 0.1))
    }

    @Test func aFileOutsideGoesToTheWindowWithAVaultNotToTheEmptyOneInFront() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let working = makeModel()
        await working.open(folder: folder.url)
        let session = try #require(working.session)
        // A window without a vault that became key last (what a window opened by Finder looks like).
        let empty = makeModel()
        let opener = NoteLinkOpener()
        opener.register(working)
        opener.register(empty)
        opener.markActive(empty)

        let failure = await opener.openFile(outside.url.appendingPathComponent("Loose.md"))
        #expect(failure == nil)
        #expect(session.externalFile?.name == "Loose.md")
        #expect(empty.session == nil)
        #expect(opener.openModels.count == 2)
    }

    @Test func aFileInTheVaultOpensInTheWindowThatHasItEvenWhenAnotherIsKey() async throws {
        let first = try TempFolder()
        try first.write("a.md", "# A\n")
        let second = try TempFolder()
        try second.write("b.md", "# B\n")
        let one = makeModel()
        await one.open(folder: first.url)
        let two = makeModel()
        await two.open(folder: second.url)
        let opener = NoteLinkOpener()
        opener.register(one)
        opener.register(two)
        opener.markActive(two)

        let failure = await opener.openFile(first.url.appendingPathComponent("a.md"))
        #expect(failure == nil)
        #expect(one.session?.selection == "a.md")
        #expect(two.session?.externalFile == nil)
        #expect(opener.openModels.count == 2)
    }

    @Test func aFileWithoutAnyWindowAsksForOneAndWaitsForIt() async throws {
        let folder = try TempFolder()
        try folder.write("a.md", "# A\n")
        let outside = try TempFolder()
        try outside.write("Loose.md", "# Loose\n")
        let opener = NoteLinkOpener()
        var asked = 0
        opener.needsWindow = { asked += 1 }

        opener.handle([outside.url.appendingPathComponent("Loose.md")])
        opener.handle([outside.url.appendingPathComponent("Loose.md")])
        #expect(asked == 1)
        #expect(opener.fileQueue.count == 2)

        let model = makeModel()
        await model.open(folder: folder.url)
        let session = try #require(model.session)
        opener.register(model)
        #expect(await eventually { opener.fileQueue.isEmpty && session.externalFile?.name == "Loose.md" })
    }
}
