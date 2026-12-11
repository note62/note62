import Foundation
import Testing
import VaultKit

@testable import IndexKit

/// Renaming and moving with the links fixed (docs/02, "Přejmenování a přesun", and docs/05).
/// A vault with an index and a ``LinkRefactor`` for the tests.
struct LinkFixture {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer
    let refactor: LinkRefactor

    init(files: [String: String] = [:], binary: [String] = []) throws {
        env = try TestVault()
        for (path, text) in files { try env.write(path, text) }
        for path in binary { try env.writeData(path, Data([0x89, 0x50])) }
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
        refactor = LinkRefactor(vault: env.vault, index: index)
    }

    func sync() async throws { try await indexer.sync() }

    func text(_ path: String) throws -> String {
        try String(contentsOfFile: env.path(path), encoding: .utf8)
    }

    /// Every file of the vault with its bytes.
    func contents() throws -> [String: Data] {
        var result: [String: Data] = [:]
        let root = env.root
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        else { return result }
        for case let url as URL in walker {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let path = String(url.path.dropFirst(root.path.count + 1))
            if path.hasPrefix(".note62/") { continue }
            result[path] = try Data(contentsOf: url)
        }
        return result
    }

    /// Does the plan and brings the index up to date, as the app does.
    @discardableResult
    func perform(_ plan: LinkChangePlan) async throws -> LinkChangeReceipt {
        let receipt = try refactor.apply(plan)
        try await indexer.recordRewrites(receipt)
        for move in plan.moves where move.kind != .attachment {
            try await indexer.recordMove(from: move.from, to: move.to)
        }
        try await sync()
        return receipt
    }

    /// The links that are broken now.
    func brokenLinks() async throws -> [String] {
        try await index.unresolvedLinks(includeAmbiguous: true).map { "\($0.source.path): \($0.link.target)" }.sorted()
    }
}

/// Renaming and moving with the links fixed (docs/02, "Přejmenování a přesun", and docs/05).
struct LinkRefactorTests {
    // MARK: Renaming a note

    static let renameVault: [String: String] = [
        "Notes/Old.md": "# Old\n\nSelf [[Old#Section]] and [[#Section]].\n\n## Section\n",
        "Notes/Other.md": """
        Plain [[Old]], alias [[Old|the old one]], heading [[Old#Section]], block [[Old#^blk]], embed ![[Old]].
        Markdown [text](Old.md), with anchor [text](Old.md#Section), spaced [x](<Old.md>).
        Path [[Notes/Old]], and again `[[Old]]` in code.

        ```
        [[Old]] [t](Old.md)
        ```
        Hidden %% [[Old]] %% comment.
        """,
        "Top.md": "From the top: [[Old]], [[notes/old|lower]], [t](Notes/Old.md), [[Other]].\n",
        "Unrelated.md": "Nothing to see: [[Other]] and [[Unrelated]].\n",
    ]

    @Test func renamingANoteFixesEveryStyleOfLink() async throws {
        let fx = try LinkFixture(files: Self.renameVault)
        try await fx.sync()
        let before = try fx.contents()
        let plan = try await fx.refactor.planRename("Notes/Old.md", to: "New.md")

        #expect(plan.moves.map(\.to) == ["Notes/New.md"])
        #expect(plan.edits.map(\.path) == ["Notes/Old.md", "Notes/Other.md", "Top.md"])
        #expect(plan.changedNoteCount == 3)
        #expect(try fx.contents() == before, "A plan writes nothing")

        try await fx.perform(plan)
        #expect(try fx.text("Notes/New.md") == "# Old\n\nSelf [[New#Section]] and [[#Section]].\n\n## Section\n")
        #expect(
            try fx.text("Notes/Other.md") == """
                Plain [[New]], alias [[New|the old one]], heading [[New#Section]], block [[New#^blk]], embed ![[New]].
                Markdown [text](New.md), with anchor [text](New.md#Section), spaced [x](<New.md>).
                Path [[Notes/New]], and again `[[Old]]` in code.

                ```
                [[Old]] [t](Old.md)
                ```
                Hidden %% [[Old]] %% comment.
                """)
        #expect(try fx.text("Top.md") == "From the top: [[New]], [[Notes/New|lower]], [t](Notes/New.md), [[Other]].\n")
        #expect(try fx.contents()["Unrelated.md"] == before["Unrelated.md"])
        #expect(!fx.env.exists("Notes/Old.md"))
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test func aLinkByAnAliasNeedsNoChange() async throws {
        let fx = try LinkFixture(files: [
            "Dog.md": "---\naliases: [Bobík]\n---\nHi\n",
            "Other.md": "[[Dog]] and [[Bobík]]\n",
        ])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Dog.md", to: "Canine.md")
        #expect(plan.edits.map(\.path) == ["Other.md"])
        try await fx.perform(plan)
        #expect(try fx.text("Other.md") == "[[Canine]] and [[Bobík]]\n")
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test func fileFormatDetailsOutsideTheLinksStayAsTheyAre() async throws {
        let fx = try LinkFixture()
        try fx.env.writeData("Old.md", Data("Old\n".utf8))
        let crlf = "Line one\r\nSee [[Old]] now\r\nlast without newline"
        try fx.env.writeData("Crlf.md", Data(crlf.utf8))
        try fx.env.writeData("Bom.md", Data([0xEF, 0xBB, 0xBF] + Array("[[Old]]\n\n\n".utf8)))
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Old.md", to: "New.md")
        try await fx.perform(plan)
        #expect(
            try Data(contentsOf: URL(fileURLWithPath: fx.env.path("Crlf.md")))
                == Data(
                    "Line one\r\nSee [[New]] now\r\nlast without newline".utf8))
        #expect(
            try Data(contentsOf: URL(fileURLWithPath: fx.env.path("Bom.md")))
                == Data(
                    [0xEF, 0xBB, 0xBF] + Array("[[New]]\n\n\n".utf8)))
    }

    @Test func renamingToAnUnicodeNameKeepsThePercentEncoding() async throws {
        let fx = try LinkFixture(files: [
            "Úkol.md": "x\n",
            "Other.md": "[a](%C3%9Akol.md) [b](<Úkol.md>) [c](Úkol.md) [[U\u{301}kol]]\n",
        ])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Úkol.md", to: "Nový úkol (2).md")
        try await fx.perform(plan)
        #expect(
            try fx.text("Other.md")
                == "[a](Nov%C3%BD%20%C3%BAkol%20%282%29.md) [b](<Nový úkol (2).md>) [c](Nový%20úkol%20%282%29.md) [[Nový úkol (2)]]\n"
        )
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test func aNameThatCannotBeWrittenInAWikilinkIsReported() async throws {
        let fx = try LinkFixture(files: ["Old.md": "x\n", "Other.md": "[[Old]] [m](Old.md)\n"])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Old.md", to: "A|B.md")
        #expect(plan.warnings.map(\.kind) == [.cannotKeepLink])
        try await fx.perform(plan)
        #expect(try fx.text("Other.md") == "[[Old]] [m](A%7CB.md)\n".replacingOccurrences(of: "%7C", with: "|"))
    }

    // MARK: Same names in several folders

    @Test func aPathStaysAPathAndTheNearestNoteIsKept() async throws {
        let fx = try LinkFixture(files: [
            "A/Todo.md": "a\n",
            "B/Todo.md": "b\n",
            "A/Here.md": "[[Todo]] [[A/Todo]] [[../B/Todo]]\n",
            "B/There.md": "[[Todo]] [[A/Todo]] [[B/Todo]]\n",
            "Root.md": "[[Todo]] [[A/Todo]] [[B/Todo]]\n",
        ])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("A/Todo.md", to: "Done.md")
        try await fx.perform(plan)
        // `[[Todo]]` in `A` meant A/Todo.md, in `B` it meant B/Todo.md, at the root it was ambiguous.
        #expect(try fx.text("A/Here.md") == "[[Done]] [[A/Done]] [[../B/Todo]]\n")
        #expect(try fx.text("B/There.md") == "[[Todo]] [[A/Done]] [[B/Todo]]\n")
        #expect(try fx.text("Root.md") == "[[Todo]] [[A/Done]] [[B/Todo]]\n")
    }

    @Test func aNewNameThatWouldMeanAnotherNoteGetsAPath() async throws {
        let fx = try LinkFixture(files: [
            "X/Alpha.md": "x\n",
            "Y/Beta.md": "y\n",
            "Root.md": "[[Alpha]] [[Beta]]\n",
            "X/Inside.md": "[[Alpha]] [[Beta]]\n",
        ])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("X/Alpha.md", to: "Beta.md")
        try await fx.perform(plan)
        // From the root `[[Beta]]` would be a tie between X and Y now: both links get their folder.
        #expect(try fx.text("Root.md") == "[[X/Beta]] [[Y/Beta]]\n")
        // `[[Beta]]` in X meant Y/Beta.md and would mean the note next to it now, so it gets its folder.
        #expect(try fx.text("X/Inside.md") == "[[Beta]] [[Y/Beta]]\n")
        #expect(try await fx.brokenLinks().isEmpty)
    }

    // MARK: Moving a note

    static let moveVault: [String: String] = [
        "Inbox/Report.md": """
        # Report
        Sibling [[Sibling]], by path [[Inbox/Sibling]], relative [[./Sibling]] and [[../Top]].
        Markdown [s](Sibling.md), [t](../Top.md), ![p](attachments/chart.png), ![[chart.png]], [[#Own]].
        Broken [m](missing.md) and [[Nowhere]].
        Shared ![[shared.png]] and ![s](attachments/shared.png).
        ## Own
        """,
        "Inbox/Sibling.md": "sibling\n",
        "Inbox/Other.md": "Back to [[Report]] and [r](Report.md) and ![[Report#Own]].\n",
        "Top.md": "Top [[Report]] [[Inbox/Report]] [r](Inbox/Report.md#Own)\n",
        "Archive/Sibling.md": "another sibling\n",
        "Archive/Note.md": "[[Sibling]] [[Report]]\n",
        "Third.md": "![[shared.png]]\n",
    ]
    static let moveBinaries = ["Inbox/attachments/chart.png", "Inbox/attachments/shared.png"]

    @Test func movingANoteFixesLinksToItAndFromItAndMovesItsOwnAttachments() async throws {
        let fx = try LinkFixture(files: LinkRefactorTests.moveVault, binary: LinkRefactorTests.moveBinaries)
        try await fx.sync()
        let plan = try await fx.refactor.planMove(from: "Inbox/Report.md", to: "Archive/Report.md")
        #expect(
            plan.moves.map { "\($0.kind.rawValue):\($0.from)->\($0.to):\($0.reason.rawValue)" } == [
                "note:Inbox/Report.md->Archive/Report.md:requested",
                "attachment:Inbox/attachments/chart.png->Archive/attachments/chart.png:exclusiveAttachment",
            ])
        try await fx.perform(plan)

        // Outgoing links: names that still find the same file stay, the others become paths or are recomputed.
        #expect(
            try fx.text("Archive/Report.md") == """
                # Report
                Sibling [[Inbox/Sibling]], by path [[Inbox/Sibling]], relative [[../Inbox/Sibling]] and [[../Top]].
                Markdown [s](../Inbox/Sibling.md), [t](../Top.md), ![p](attachments/chart.png), ![[chart.png]], [[#Own]].
                Broken [m](../Inbox/missing.md) and [[Nowhere]].
                Shared ![[shared.png]] and ![s](../Inbox/attachments/shared.png).
                ## Own
                """)
        // Incoming links.
        #expect(
            try fx.text("Inbox/Other.md") == "Back to [[Report]] and [r](../Archive/Report.md) and ![[Report#Own]].\n")
        #expect(try fx.text("Top.md") == "Top [[Report]] [[Archive/Report]] [r](Archive/Report.md#Own)\n")
        #expect(try fx.text("Archive/Note.md") == "[[Sibling]] [[Report]]\n")
        // The attachment used by this note only moved, the shared one stayed.
        #expect(fx.env.exists("Archive/attachments/chart.png"))
        #expect(!fx.env.exists("Inbox/attachments/chart.png"))
        #expect(fx.env.exists("Inbox/attachments/shared.png"))
        #expect(
            try await fx.brokenLinks()
                == ["Archive/Report.md: Nowhere", "Archive/Report.md: ../Inbox/missing.md"].sorted())
    }

    @Test func movingBackRestoresTheOriginalLinks() async throws {
        let fx = try LinkFixture(files: LinkRefactorTests.moveVault, binary: LinkRefactorTests.moveBinaries)
        try await fx.sync()
        let before = try fx.contents()
        try await fx.perform(try await fx.refactor.planMove(from: "Inbox/Report.md", to: "Archive/Report.md"))
        try await fx.perform(try await fx.refactor.planMove(from: "Archive/Report.md", to: "Inbox/Report.md"))
        let after = try fx.contents()
        // Names that had to become paths on the way there are paths now; everything that was a relative path again is.
        #expect(Set(after.keys) == Set(before.keys))
        #expect(try await fx.brokenLinks() == ["Inbox/Report.md: Nowhere", "Inbox/Report.md: missing.md"])
        #expect(after["Inbox/Other.md"] == before["Inbox/Other.md"])
        #expect(after["Top.md"] == before["Top.md"])
    }

    @Test func aMoveToAnotherFolderWithTheSameNameFreeKeepsEveryLinkWorking() async throws {
        let fx = try LinkFixture(
            files: [
                "a/One.md": "[[Two]] [t](Two.md) [[../Root]] ![](img.png)\n",
                "a/Two.md": "two\n",
                "Root.md": "[[One]]\n",
                "b/Nothing.md": "x\n",
            ], binary: ["a/img.png"])
        try await fx.sync()
        let plan = try await fx.refactor.planMove(from: "a/One.md", to: "b/c/One.md")
        try await fx.perform(plan)
        #expect(
            try fx.text("b/c/One.md")
                == "[[Two]] [t](../../a/Two.md) [[../../Root]] ![](attachments/img.png)\n")
        #expect(fx.env.exists("b/c/attachments/img.png"))
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test func anAttachmentThatCannotMoveStaysAndIsReported() async throws {
        let fx = try LinkFixture(
            files: ["a/N.md": "![](p.png) ![[q.png]]\n"], binary: ["a/p.png", "a/q.png", "b/attachments/p.png"])
        try await fx.sync()
        let plan = try await fx.refactor.planMove(from: "a/N.md", to: "b/N.md")
        #expect(plan.moves.map(\.to) == ["b/N.md", "b/attachments/q.png"])
        #expect(plan.warnings.map(\.kind) == [.attachmentNotMoved])
        try await fx.perform(plan)
        #expect(try fx.text("b/N.md") == "![](../a/p.png) ![[q.png]]\n")
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test func aNameThatLooksLikeAnExtensionKeepsMdInTheLink() async throws {
        let fx = try LinkFixture(files: [
            "Old.md": "x\n",
            "Other.md": "[[Old]] ![[Old]] [[Old|text]] [[Old#Head]] [m](Old.md)\n",
            "sub/Deep.md": "d\n",
        ])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Old.md", to: "Release.beta.md")
        #expect(plan.warnings.isEmpty)
        try await fx.perform(plan)
        #expect(
            try fx.text("Other.md")
                == "[[Release.beta.md]] ![[Release.beta.md]] [[Release.beta.md|text]] [[Release.beta.md#Head]] [m](Release.beta.md)\n"
        )
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test func aHashInANewNameIsEncodedAlsoInAngleBrackets() async throws {
        let fx = try LinkFixture(files: [
            "Old.md": "x\n",
            "Other.md": "[a](<Old.md>) [b](Old.md#Head) [c](<Old.md#Head>) [d](Old.md)\n",
        ])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Old.md", to: "New#1.md")
        #expect(plan.warnings.isEmpty)
        try await fx.perform(plan)
        #expect(
            try fx.text("Other.md")
                == "[a](<New%231.md>) [b](New%231.md#Head) [c](<New%231.md#Head>) [d](New%231.md)\n")
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test(arguments: ["rename", "move"])
    func tasksKeepTheirIdentityWhenALinkInsideThemIsRewritten(_ operation: String) async throws {
        let fx = try LinkFixture(files: [
            "Old.md": "# Old\n\n- [ ] Read [[Old]] @2026-12-20\n- [ ] Plain task\n- [ ] Write [t](Old.md)\n",
            "Other/Keep.md": "- [ ] [[Old]]\n- [ ] ![[Old]] @2026-12-20\n- [ ] Plain\n",
        ])
        try await fx.sync()
        let oldNote = try #require(try await fx.index.note(atPath: "Old.md"))
        let before = try await fx.index.tasks(inNote: oldNote.id).map { ($0.line, $0.id) }
        #expect(before.count == 3)
        let keepNote = try #require(try await fx.index.note(atPath: "Other/Keep.md"))
        let keepBefore = try await fx.index.tasks(inNote: keepNote.id).map { "\($0.line):\($0.id)" }
        #expect(keepBefore.count == 3)
        let destination = operation == "rename" ? "New.md" : "Other/Sub/Old.md"
        try await fx.perform(try await fx.refactor.planMove(from: "Old.md", to: destination))
        let newNote = try #require(try await fx.index.note(atPath: destination))
        #expect(newNote.id == oldNote.id)
        let after = try await fx.index.tasks(inNote: newNote.id)
        #expect(after.map { ($0.line, $0.id) }.map { "\($0.0):\($0.1)" } == before.map { "\($0.0):\($0.1)" })
        #expect(after[0].task.text.contains(operation == "rename" ? "[[New]]" : "[[Old]]"))
        // The same in a note that only links to the one that moved.
        let keepAfter = try await fx.index.tasks(inNote: keepNote.id)
        #expect(keepAfter.map { "\($0.line):\($0.id)" } == keepBefore)
        #expect(keepAfter[0].task.text == (operation == "rename" ? "[[New]]" : "[[Old]]"))
    }

    // MARK: Folders

    static let folderVault: [String: String] = [
        "Projects/Alpha.md":
            "[[Beta]] [b](Beta.md) [[Sub/Gamma]] [o](../Inbox.md) ![](attachments/a.png) ![[../Inbox]]\n",
        "Projects/Beta.md": "[[Alpha]] [[Inbox]] [up](../Inbox.md)\n",
        "Projects/Sub/Gamma.md": "[[Alpha]] [a](../Alpha.md) [i](../../Inbox.md)\n",
        "Inbox.md": "[[Projects/Alpha]] [[Alpha]] [m](Projects/Beta.md) [g](Projects/Sub/Gamma.md#H) [[Beta|b]]\n",
        "Other.md": "[[Gamma]] ![[a.png]] ![](Projects/attachments/a.png)\n",
    ]

    @Test func movingAFolderKeepsLinksInsideAndFixesTheOnesAcross() async throws {
        let fx = try LinkFixture(files: Self.folderVault, binary: ["Projects/attachments/a.png"])
        try await fx.sync()
        let plan = try await fx.refactor.planMove(from: "Projects", to: "Archive/2026/Projects")
        #expect(plan.moves.map(\.kind) == [.folder])
        // Notes in the folder that only link inside it are not touched.
        #expect(
            plan.edits.map(\.path) == [
                "Inbox.md", "Other.md", "Projects/Alpha.md", "Projects/Beta.md", "Projects/Sub/Gamma.md",
            ])
        try await fx.perform(plan)
        #expect(
            try fx.text("Archive/2026/Projects/Alpha.md")
                == "[[Beta]] [b](Beta.md) [[Sub/Gamma]] [o](../../../Inbox.md) ![](attachments/a.png) ![[../../../Inbox]]\n"
        )
        #expect(try fx.text("Archive/2026/Projects/Beta.md") == "[[Alpha]] [[Inbox]] [up](../../../Inbox.md)\n")
        #expect(
            try fx.text("Archive/2026/Projects/Sub/Gamma.md")
                == "[[Alpha]] [a](../Alpha.md) [i](../../../../Inbox.md)\n"
        )
        #expect(
            try fx.text("Inbox.md")
                == "[[Projects/Alpha]] [[Alpha]] [m](Archive/2026/Projects/Beta.md) [g](Archive/2026/Projects/Sub/Gamma.md#H) [[Beta|b]]\n"
        )
        #expect(try fx.text("Other.md") == "[[Gamma]] ![[a.png]] ![](Archive/2026/Projects/attachments/a.png)\n")
        #expect(!fx.env.exists("Projects"))
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test func renamingAFolderWithTheSameNamesElsewhere() async throws {
        let fx = try LinkFixture(files: [
            "A/Note.md": "[[Note]]\n",
            "B/Note.md": "[[Note]]\n",
            "Root.md": "[[A/Note]] [[B/Note]] [[Note]]\n",
            "A/Sub/Deep.md": "[[Note]]\n",
        ])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("A", to: "C")
        try await fx.perform(plan)
        #expect(try fx.text("C/Note.md") == "[[Note]]\n")
        #expect(try fx.text("C/Sub/Deep.md") == "[[Note]]\n")
        // `A/Note` found C/Note.md by its end `/Note` and still does, so nothing changes.
        #expect(try fx.text("Root.md") == "[[C/Note]] [[B/Note]] [[Note]]\n")
        #expect(try await fx.brokenLinks() == ["Root.md: Note"])
    }

    @Test func movingAnEmptyFolder() async throws {
        let fx = try LinkFixture(files: ["x.md": "x\n"])
        try FileManager.default.createDirectory(atPath: fx.env.path("empty"), withIntermediateDirectories: true)
        try await fx.sync()
        let plan = try await fx.refactor.planMove(from: "empty", to: "moved/empty")
        #expect(plan.moves.count == 1 && plan.edits.isEmpty)
        try fx.refactor.apply(plan)
        #expect(fx.env.exists("moved/empty"))
    }

    // MARK: Attachments

    @Test func renamingAnAttachmentFixesEmbedsAndImages() async throws {
        let fx = try LinkFixture(
            files: [
                "One.md": "![[photo.png|300]] ![alt](attachments/photo.png \"title\") [[photo.png]]\n",
                "sub/Two.md": "![](../attachments/photo.png) ![[attachments/photo.png]] ![[PHOTO.png#x]]\n",
            ], binary: ["attachments/photo.png"])
        try await fx.sync()
        let plan = try await fx.refactor.planMove(from: "attachments/photo.png", to: "attachments/scan 1.png")
        try await fx.perform(plan)
        #expect(
            try fx.text("One.md") == "![[scan 1.png|300]] ![alt](attachments/scan%201.png \"title\") [[scan 1.png]]\n")
        #expect(
            try fx.text("sub/Two.md")
                == "![](../attachments/scan%201.png) ![[attachments/scan 1.png]] ![[scan 1.png#x]]\n")
        #expect(try await fx.brokenLinks().isEmpty)
    }
}

/// What a rename or a move refuses, and what happens when it fails halfway.
struct LinkRefactorSafetyTests {
    // MARK: Safety

    @Test func refusesWhatCannotBeDone() async throws {
        let fx = try LinkFixture(
            files: ["a.md": "x\n", "b.md": "y\n", "dir/c.md": "z\n"], binary: ["p.png"])
        try await fx.sync()
        await #expect(throws: LinkRefactorError.notFound("nope.md")) {
            try await fx.refactor.planMove(from: "nope.md", to: "x.md")
        }
        await #expect(throws: LinkRefactorError.destinationExists("b.md")) {
            try await fx.refactor.planMove(from: "a.md", to: "b.md")
        }
        await #expect(throws: LinkRefactorError.destinationExists("b.md")) {
            try await fx.refactor.planMove(from: "dir", to: "b.md")
        }
        await #expect(throws: LinkRefactorError.invalidDestination("dir")) {
            try await fx.refactor.planMove(from: "dir", to: "dir")
        }
        await #expect(throws: LinkRefactorError.destinationExists("a.md/x.md")) {
            try await fx.refactor.planMove(from: "b.md", to: "a.md/x.md")
        }
        await #expect(throws: LinkRefactorError.movedIntoItself("dir/sub/dir")) {
            try await fx.refactor.planMove(from: "dir", to: "dir/sub/dir")
        }
        await #expect(throws: LinkRefactorError.invalidDestination("a.txt")) {
            try await fx.refactor.planMove(from: "a.md", to: "a.txt")
        }
        await #expect(throws: LinkRefactorError.invalidDestination("p.md")) {
            try await fx.refactor.planMove(from: "p.png", to: "p.md")
        }
        await #expect(throws: LinkRefactorError.invalidDestination("a.md")) {
            try await fx.refactor.planMove(from: "a.md", to: "a.md")
        }
        await #expect(throws: LinkRefactorError.invalidDestination("../out.md")) {
            try await fx.refactor.planMove(from: "a.md", to: "../out.md")
        }
        await #expect(throws: LinkRefactorError.invalidDestination(".trash/a.md")) {
            try await fx.refactor.planMove(from: "a.md", to: ".trash/a.md")
        }
        await #expect(throws: LinkRefactorError.invalidDestination("x/y")) {
            try await fx.refactor.planRename("a.md", to: "x/y")
        }
    }

    @Test func aNoteIsRenamedByLetterCaseOnly() async throws {
        let fx = try LinkFixture(files: ["note.md": "x\n", "Other.md": "[[note]] [m](note.md)\n"])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("note.md", to: "Note.md")
        #expect(plan.moves.map(\.to) == ["Note.md"])
        try await fx.perform(plan)
        // Links are matched without regard to the letter case (docs/02), so they still find the note.
        #expect(try fx.text("Other.md") == "[[note]] [m](note.md)\n")
        #expect(try await fx.brokenLinks().isEmpty)
        #expect(try await fx.index.note(atPath: "Note.md") != nil)
    }

    @Test func aStalePlanChangesNothing() async throws {
        let fx = try LinkFixture(files: ["Old.md": "x\n", "A.md": "[[Old]]\n", "B.md": "[[Old]]\n"])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Old.md", to: "New.md")
        try fx.env.write("B.md", "[[Old]] and a new edit\n")
        let before = try fx.contents()
        #expect(throws: LinkRefactorError.planChanged("B.md")) { try fx.refactor.apply(plan) }
        #expect(try fx.contents() == before)
    }

    @Test func aFailureInTheMiddleRollsEverythingBack() async throws {
        let fx = try LinkFixture(
            files: ["Old.md": "x\n", "A.md": "[[Old]] ![[p.png]]\n", "B.md": "[t](Old.md)\n", "C.md": "[[../x]]\n"],
            binary: ["p.png"])
        try await fx.sync()
        let plan = try await fx.refactor.planMove(from: "Old.md", to: "deep/er/New.md")
        // After the plan something blocks the destination folder: a file where a folder would be.
        try fx.env.write("deep", "I am a file\n")
        let before = try fx.contents()
        do {
            try fx.refactor.apply(plan)
            Issue.record("The move should fail")
        } catch let error as LinkRefactorError {
            guard case .failed(_, _, let rolledBack) = error else {
                Issue.record("Wrong error \(error)")
                return
            }
            #expect(rolledBack)
        }
        #expect(try fx.contents() == before)
        #expect(!FileManager.default.fileExists(atPath: fx.env.path("deep/er")))
    }

    @Test func aRollbackAlsoRemovesTheFoldersItCreated() async throws {
        let fx = try LinkFixture(files: ["n.md": "![](p.png) [[Old]]\n", "Old.md": "o\n"], binary: ["p.png"])
        try await fx.sync()
        let plan = try await fx.refactor.planMove(from: "n.md", to: "new/n.md")
        #expect(plan.moves.map(\.to) == ["new/n.md", "new/attachments/p.png"])
        // The note moves first and creates `new/`; the attachment then finds a file where its folder should be.
        try fx.env.write("new-blocker", "x\n")
        let before = try fx.contents()
        let blocked = try await fx.refactor.planMove(from: "n.md", to: "new/n.md")
        var steps = blocked
        steps.moves[1].to = "new-blocker/p.png"
        do {
            try fx.refactor.apply(steps)
            Issue.record("The move should fail")
        } catch let error as LinkRefactorError {
            guard case .failed(_, _, let rolledBack) = error else {
                Issue.record("Wrong error \(error)")
                return
            }
            #expect(rolledBack)
        }
        #expect(try fx.contents() == before)
        #expect(
            !FileManager.default.fileExists(atPath: fx.env.path("new")), "The folder created for the first move is gone"
        )
    }

    @Test func undoTakesTheWholeOperationBack() async throws {
        let fx = try LinkFixture(files: LinkRefactorTests.moveVault, binary: LinkRefactorTests.moveBinaries)
        try await fx.sync()
        let before = try fx.contents()
        let plan = try await fx.refactor.planMove(from: "Inbox/Report.md", to: "New/Folder/Report.md")
        let receipt = try await fx.perform(plan)
        #expect(try fx.contents() != before)
        #expect(receipt.editedPaths.contains("New/Folder/Report.md"))
        try fx.refactor.undo(receipt)
        #expect(try fx.contents() == before)
        #expect(!FileManager.default.fileExists(atPath: fx.env.path("New")), "The folders that were created are gone")
    }

    @Test func undoRefusesWhenANoteWasEditedSince() async throws {
        let fx = try LinkFixture(files: ["Old.md": "x\n", "A.md": "[[Old]]\n"])
        try await fx.sync()
        let receipt = try await fx.perform(try await fx.refactor.planRename("Old.md", to: "New.md"))
        try fx.env.write("A.md", "[[New]] edited\n")
        #expect(throws: LinkRefactorError.planChanged("A.md")) { try fx.refactor.undo(receipt) }
        #expect(fx.env.exists("New.md"))
        #expect(!fx.env.exists("Old.md"))
    }

    @Test func aBrokenLinkInAMovedNoteKeepsPointingToTheSamePlace() async throws {
        let fx = try LinkFixture(files: [
            "a/n.md": "[x](missing.md) [[./gone]] [[nothing]]\n", "b/other.md": "o\n",
        ])
        try await fx.sync()
        try await fx.perform(try await fx.refactor.planMove(from: "a/n.md", to: "b/n.md"))
        #expect(try fx.text("b/n.md") == "[x](../a/missing.md) [[../a/gone]] [[nothing]]\n")
    }
}
