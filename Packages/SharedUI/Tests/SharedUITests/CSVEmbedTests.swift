import Foundation
import PreviewKit
import Testing
import VaultKit

@testable import SharedUI

/// `![[data/sales.csv]]` and `![](data/sales.csv)` in a note: the page gets the table of the file (docs/22).
@MainActor
@Suite struct CSVEmbedTests {
    private let sales = "date;qty\n2026-01-02;3\n2026-01-01;1\n"

    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("data/sales.csv", sales)
        try folder.write("N.md", "![[data/sales.csv]]\n")
        return folder
    }

    private func tree(_ vault: Vault) throws -> NoteLinkIndex {
        let scan = try vault.scan()
        let root = try #require(scan.root)
        return NoteLinkIndex(root: TreeItem(node: root))
    }

    @Test func theTextIsTheTableOfTheFile() throws {
        let folder = try vaultFolder()
        let vault = try Vault.open(at: folder.url)
        let text = "![[data/sales.csv]] ![[sales.csv]] ![[none.csv]]"
        let files = CSVEmbeds.files(in: text, from: "N.md", index: try tree(vault))
        #expect(files.wikilinks == ["data/sales.csv": "data/sales.csv", "sales.csv": "data/sales.csv"])
        let texts = CSVEmbeds.texts(of: files, vault: vault)
        #expect(texts == ["data/sales.csv.n62csv.md": CSVFile.previewMarkdown(for: sales)])
        let links = CSVEmbeds.links(of: files)
        #expect(links["sales.csv"]?.path == "data/sales.csv.n62csv.md")
    }

    @Test func anImageIsFoundByItsPathRelativeToTheNote() throws {
        let folder = try vaultFolder()
        let vault = try Vault.open(at: folder.url)
        let index = try tree(vault)
        let beside = CSVEmbeds.files(in: "![](data/sales.csv)", from: "N.md", index: index)
        #expect(beside.paths == ["data/sales.csv"])
        #expect(beside.wikilinks.isEmpty)
        #expect(beside.images == ["data/sales.csv": "data/sales.csv"])
        let otherCase = CSVEmbeds.files(in: "![](data/SALES.csv)", from: "N.md", index: index)
        #expect(CSVEmbeds.links(of: otherCase)["data/SALES.csv"]?.path == "data/sales.csv.n62csv.md")
        let up = CSVEmbeds.files(in: "![x](../data/sales.csv)", from: "Deep/N.md", index: index)
        #expect(up.paths == ["data/sales.csv"])
        #expect(CSVEmbeds.texts(of: up, vault: vault).keys.sorted() == ["data/sales.csv.n62csv.md"])
    }

    @Test func onlyEmbedsOfExistingCSVFilesCount() throws {
        let folder = try vaultFolder()
        let vault = try Vault.open(at: folder.url)
        let index = try tree(vault)
        #expect(CSVEmbeds.files(in: "[[data/sales.csv]] [a](data/sales.csv)", from: "N.md", index: index) == .init())
        #expect(CSVEmbeds.files(in: "```\n![[data/sales.csv]]\n```\n", from: "N.md", index: index) == .init())
        #expect(CSVEmbeds.files(in: "![](https://example.com/a.csv)", from: "N.md", index: index) == .init())
        #expect(CSVEmbeds.files(in: "![](data/none.csv)", from: "N.md", index: index) == .init())
        #expect(CSVEmbeds.mightEmbed("![[a.CSV]]"))
        #expect(!CSVEmbeds.mightEmbed("[[a.csv]]"))
        #expect(!CSVEmbeds.mightEmbed("![[a.png]]"))
    }

    @Test func aFileOverTheLimitIsAMissingEmbed() throws {
        let folder = try TempFolder()
        try folder.write("big.csv", "a,b\n" + String(repeating: "1,2\n", count: DiagramEmbeds.maxBytes / 4 + 10))
        let vault = try Vault.open(at: folder.url)
        let files = CSVEmbeds.files(in: "![[big.csv]]", from: "N.md", index: try tree(vault))
        #expect(files.paths == ["big.csv"])
        #expect(CSVEmbeds.texts(of: files, vault: vault).isEmpty)
    }

    @Test func theHostGivesThePageTheTableAndFollowsTheFile() async throws {
        let folder = try vaultFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let host = PreviewHost()
        host.attach(session)
        host.updateLinks(root: session.root, note: "N.md")
        host.show(text: "![[data/sales.csv]]\n", path: "N.md")
        let key = "data/sales.csv.n62csv.md"
        #expect(await eventually { host.controller.environment.embeddedNotes[key] != nil })
        #expect(host.controller.environment.links["data/sales.csv"]?.path == key)
        let before = session.diagramRevision
        try folder.write("data/sales.csv", "date;qty\n2027-05-05;9\n")
        #expect(await eventually { session.diagramRevision > before })
        host.refreshDiagramEmbeds()
        #expect(await eventually { host.controller.environment.embeddedNotes[key]?.contains("2027") == true })
        host.show(text: "no table\n", path: "N.md")
        #expect(await eventually { host.controller.environment.embeddedNotes.isEmpty })
    }

    @Test func thePathOfThePageMapsBackToTheFile() {
        #expect(CSVFile.embedPath(for: "data/sales.csv") == "data/sales.csv.n62csv.md")
        #expect(CSVFile.filePath(fromEmbedPath: "data/sales.csv.n62csv.md") == "data/sales.csv")
        #expect(CSVFile.filePath(fromEmbedPath: "N.md") == nil)
        #expect(CSVFile.filePath(fromEmbedPath: ".n62csv.md") == nil)
    }

    @Test func aChangeOfAProtectedCSVFileCountsAsARevision() {
        #expect(VaultSession.mayTouchDiagram(.changed("data/sales.csv")))
        #expect(VaultSession.mayTouchDiagram(.changed("data/sales.csv.n62lock")))
        #expect(!VaultSession.mayTouchDiagram(.changed("data/sales.txt.n62lock")))
    }
}
