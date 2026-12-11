import Foundation
import Testing

@testable import SharedUI

@Suite struct NoteLinkIndexTests {
    private func note(_ path: String) -> TreeItem {
        TreeItem(id: path, name: (path as NSString).lastPathComponent, kind: .note)
    }

    private func folder(_ path: String, _ children: [TreeItem]) -> TreeItem {
        TreeItem(id: path, name: (path as NSString).lastPathComponent, kind: .folder, children: children)
    }

    private var index: NoteLinkIndex {
        let root = TreeItem(
            id: "", name: "Vault", kind: .folder,
            children: [
                folder(
                    "A",
                    [note("A/Main.md"), note("A/Local.md"), folder("A/Deep", [note("A/Deep/Local.md")])]),
                folder("B", [note("B/Local.md"), note("B/Unique Note.md")]),
                note("Inbox.md"),
            ])
        return NoteLinkIndex(root: root)
    }

    @Test func resolvesAUniqueName() {
        #expect(index.resolve("Unique Note", from: "Inbox.md") == NoteLinkTarget(path: "B/Unique Note.md"))
        #expect(index.resolve("unique note", from: "Inbox.md")?.path == "B/Unique Note.md")
        #expect(index.resolve("Unique Note.md", from: "Inbox.md")?.path == "B/Unique Note.md")
    }

    @Test func anExactPathWins() {
        #expect(index.resolve("A/Deep/Local", from: "B/Local.md") == NoteLinkTarget(path: "A/Deep/Local.md"))
        #expect(index.resolve("Deep/Local", from: "B/Local.md") == NoteLinkTarget(path: "A/Deep/Local.md"))
    }

    @Test func theNearestNoteWinsAmongDuplicates() {
        #expect(index.resolve("Local", from: "A/Main.md") == NoteLinkTarget(path: "A/Local.md"))
        #expect(index.resolve("Local", from: "A/Deep/Local.md")?.path == "A/Deep/Local.md")
    }

    @Test func equalDistanceIsAmbiguous() {
        let result = index.resolve("Local", from: "Inbox.md")
        #expect(result?.isAmbiguous == true)
    }

    @Test func notesThatDifferInCaseOnlyKeepTheirOwnSpelling() {
        let root = TreeItem(
            id: "", name: "Vault", kind: .folder,
            children: [note("Foo.md"), note("foo.md"), note("Inbox.md")])
        let index = NoteLinkIndex(root: root)
        #expect(index.resolve("Foo", from: "Inbox.md")?.path == "Foo.md")
        #expect(index.resolve("foo", from: "Inbox.md")?.path == "foo.md")
        #expect(index.resolve("FOO", from: "Inbox.md")?.isAmbiguous == true)
        let targets = index.targets(from: "Inbox.md")
        #expect(targets["Foo"]?.path == "Foo.md")
        #expect(targets["foo"]?.path == "foo.md")
    }

    @Test func anExactCaseMatchWinsBeforeTheFolderDistance() {
        let root = TreeItem(
            id: "", name: "Vault", kind: .folder,
            children: [
                folder("A", [note("A/Main.md"), note("A/foo.md")]),
                folder("B", [note("B/Foo.md")]),
            ])
        let index = NoteLinkIndex(root: root)
        // Like `LinkResolver`: the exact spelling is not the nearest, but it wins.
        #expect(index.resolve("Foo", from: "A/Main.md") == NoteLinkTarget(path: "B/Foo.md"))
        #expect(index.resolve("foo", from: "A/Main.md") == NoteLinkTarget(path: "A/foo.md"))
        #expect(index.resolve("FOO", from: "A/Main.md")?.path == "A/foo.md")
    }

    @Test func unknownTargetsAreNil() {
        #expect(index.resolve("Nothing", from: "Inbox.md") == nil)
        #expect(index.resolve("", from: "Inbox.md") == nil)
    }

    @Test func targetsListsNamesAndPathsInBothCases() {
        let targets = index.targets(from: "A/Main.md")
        #expect(targets["Local"]?.path == "A/Local.md")
        #expect(targets["local"]?.path == "A/Local.md")
        #expect(targets["A/Deep/Local"]?.path == "A/Deep/Local.md")
        #expect(targets["B/Unique Note"]?.path == "B/Unique Note.md")
    }
}
