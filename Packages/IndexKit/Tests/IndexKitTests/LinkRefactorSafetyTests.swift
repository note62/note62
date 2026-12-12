import Foundation
import Testing
import VaultKit

@testable import IndexKit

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
        // Links are matched without regard to the letter case, and are written in the new case (docs/02).
        #expect(try fx.text("Other.md") == "[[Note]] [m](Note.md)\n")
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

    @Test func refusesToMoveIntoAnIgnoredPlace() async throws {
        let fx = try LinkFixture(files: ["N.md": "x\n", "dir/M.md": "m\n"])
        try await fx.sync()
        let ignoring = try Vault.open(at: fx.env.root, ignore: IgnoreRules(patterns: ["Archive/"]))
        let refactor = LinkRefactor(vault: ignoring, index: fx.index)
        await #expect(throws: LinkRefactorError.invalidDestination("Archive/N.md")) {
            try await refactor.planMove(from: "N.md", to: "Archive/N.md")
        }
        await #expect(throws: LinkRefactorError.invalidDestination("Archive")) {
            try await refactor.planMove(from: "dir", to: "Archive")
        }
    }

    @Test func aMovedNoteThatChangedSinceThePlanIsNotMoved() async throws {
        let fx = try LinkFixture(files: ["N.md": "no links\n", "dir/M.md": "m\n"])
        try await fx.sync()
        let plan = try await fx.refactor.planMove(from: "N.md", to: "dir/N.md")
        #expect(plan.edits.isEmpty)
        try fx.env.write("N.md", "an edit made after the plan\n")
        let before = try fx.contents()
        #expect(throws: LinkRefactorError.planChanged("N.md")) { try fx.refactor.apply(plan) }
        #expect(try fx.contents() == before)
        // The same for a folder.
        let folderPlan = try await fx.refactor.planMove(from: "dir", to: "moved")
        try fx.env.write("dir/M.md", "changed\n")
        #expect(throws: LinkRefactorError.planChanged("dir/M.md")) { try fx.refactor.apply(folderPlan) }
        #expect(fx.env.exists("dir/M.md"))
    }

    @Test func anAttachmentStaysWhenItsFolderIsBlockedByAFile() async throws {
        let fx = try LinkFixture(
            files: ["a/N.md": "![](p.png)\n"], binary: ["a/p.png", "b/attachments"])
        try await fx.sync()
        let plan = try await fx.refactor.planMove(from: "a/N.md", to: "b/N.md")
        #expect(plan.moves.map(\.to) == ["b/N.md"])
        #expect(plan.warnings.map(\.kind) == [.attachmentNotMoved])
        try await fx.perform(plan)
        #expect(try fx.text("b/N.md") == "![](../a/p.png)\n")
    }

    @Test func aDestinationWithParenthesesInAngleBracketsIsReadBack() async throws {
        let fx = try LinkFixture(files: ["Old.md": "x\n", "Other.md": "[x](<Old.md>) [y](Old.md)\n"])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Old.md", to: "New).md")
        #expect(plan.warnings.isEmpty)
        try await fx.perform(plan)
        #expect(try fx.text("Other.md") == "[x](<New).md>) [y](New%29.md)\n")
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test func refusesToMoveAFolderWhoseContentWouldBeIgnoredThere() async throws {
        let fx = try LinkFixture(files: ["Projects/Note.md": "n\n", "Other.md": "[[Note]]\n"])
        try await fx.sync()
        let ignoring = try Vault.open(at: fx.env.root, ignore: IgnoreRules(patterns: ["Archive/*.md"]))
        let refactor = LinkRefactor(vault: ignoring, index: fx.index)
        await #expect(throws: LinkRefactorError.invalidDestination("Archive")) {
            try await refactor.planMove(from: "Projects", to: "Archive")
        }
    }

    @Test func undoRefusesWhenAMovedOnlyNoteWasEditedSince() async throws {
        let fx = try LinkFixture(files: ["A/Note.md": "plain\n", "B/Sibling.md": "s\n"])
        try await fx.sync()
        let receipt = try await fx.perform(try await fx.refactor.planMove(from: "A/Note.md", to: "B/Note.md"))
        try fx.env.write("B/Note.md", "plain\n[x](Sibling.md)\n")
        let before = try fx.contents()
        #expect(throws: LinkRefactorError.planChanged("B/Note.md")) { try fx.refactor.undo(receipt) }
        #expect(try fx.contents() == before)
        // Untouched, it goes back.
        try fx.env.write("B/Note.md", "plain\n")
        try await fx.sync()
        try fx.refactor.undo(receipt)
        #expect(fx.env.exists("A/Note.md"))
    }

    @Test(arguments: [
        "Release:2026.md", "a?b.md", "a b#c.md", "x<y>.md", "q\"r.md", "it's.md", "back\\slash.md", "100%.md",
        "(paren).md", "[brackets].md", "čeština ěšč.md", "mailto:x.md", "-dash.md", "~tilde.md",
    ])
    func anyNameIsReadBackFromTheLinksThatPointToIt(_ name: String) async throws {
        let fx = try LinkFixture(files: [
            "Old.md": "x\n", "sub/Deep.md": "d\n",
            "Other.md": "[a](Old.md) [b](<Old.md>) [c](./Old.md#H) ![d](Old.md) [[Old]]\n",
            "sub/Inner.md": "[e](../Old.md) [f](<../Old.md>)\n",
        ])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Old.md", to: name)
        try await fx.perform(plan)
        // Whatever was written, the index reads every link as pointing to the renamed note.
        // A name with `#`, `[` or `]` cannot be written in a wikilink: that link stays (broken) and is reported.
        let wikiLinkable = !name.contains("#") && !name.contains("[") && !name.contains("]")
        #expect(try await fx.brokenLinks() == (wikiLinkable ? [] : ["Other.md: Old"]), "\(name): \(plan.warnings)")
        let note = try #require(try await fx.index.note(atPath: name))
        let linking = try await fx.index.backlinks(to: note.id).map(\.source.path)
        #expect(Set(linking) == ["Other.md", "sub/Inner.md"], "\(name)")
        #expect(wikiLinkable || !plan.warnings.isEmpty)
    }

    @Test func notesWithABOMAreMovedRenamedAndUndoneWithoutRewrites() async throws {
        let fx = try LinkFixture()
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        try fx.env.writeData("A/Note.md", Data(bom + Array("# With BOM\r\ntext\r\n".utf8)))
        try fx.env.writeData("A/Sub/Deep.md", Data(bom + Array("deep\n".utf8)))
        try fx.env.write("B/Other.md", "o\n")
        try await fx.sync()
        let before = try fx.contents()

        // Move, rename, and a folder: none rewrites anything, so each is only checked by the hash.
        let moved = try await fx.perform(try await fx.refactor.planMove(from: "A/Note.md", to: "B/Note.md"))
        let renamed = try await fx.perform(try await fx.refactor.planRename("B/Note.md", to: "Renamed.md"))
        let folder = try await fx.perform(try await fx.refactor.planMove(from: "A", to: "C/A"))
        let original = try #require(before["A/Note.md"])
        #expect(original.starts(with: bom))
        #expect(try fx.contents()["B/Renamed.md"] == original, "Bytes (BOM, CRLF) are untouched")
        #expect(try fx.contents()["C/A/Sub/Deep.md"] == before["A/Sub/Deep.md"])
        try fx.refactor.undo(folder)
        try fx.refactor.undo(renamed)
        try fx.refactor.undo(moved)
        #expect(try fx.contents() == before)
    }

    @Test func taskIdsFollowTheTextWhenANoteWasEditedAlongWithTheMove() async throws {
        let fx = try LinkFixture(files: [
            "A.md": "- [ ] Alpha one\n- [ ] Beta two\n- [ ] Link [[Target]]\n", "Target.md": "t\n",
        ])
        try await fx.sync()
        let note = try #require(try await fx.index.note(atPath: "A.md"))
        let ids = Dictionary(
            uniqueKeysWithValues: try await fx.index.tasks(inNote: note.id).map { ($0.task.text, $0.id) })
        // A plain move together with an edit that swaps the first two tasks: identity goes by text, not by line.
        try fx.env.move("A.md", "B.md")
        try fx.env.write("B.md", "- [ ] Beta two\n- [ ] Alpha one\n- [ ] Link [[Target]]\n")
        try await fx.indexer.recordMove(from: "A.md", to: "B.md")
        let moved = try #require(try await fx.index.note(atPath: "B.md"))
        let after = try await fx.index.tasks(inNote: moved.id)
        #expect(after.map(\.task.text) == ["Beta two", "Alpha one", "Link [[Target]]"])
        #expect(after.map(\.id) == [ids["Beta two"], ids["Alpha one"], ids["Link [[Target]]"]].compactMap { $0 })

        // After a rewrite by the refactor the hints hold only for the text it wrote.
        let plan = try await fx.refactor.planRename("Target.md", to: "Goal.md")
        let receipt = try fx.refactor.apply(plan)
        try fx.env.write("B.md", "- [ ] Alpha one\n- [ ] Beta two\n- [ ] Link [[Goal]]\n- [ ] Extra\n")
        try await fx.indexer.recordRewrites(receipt)
        try await fx.indexer.recordMove(from: "Target.md", to: "Goal.md")
        try await fx.sync()
        let final = try await fx.index.tasks(inNote: moved.id)
        #expect(final.map(\.task.text) == ["Alpha one", "Beta two", "Link [[Goal]]", "Extra"])
        #expect(
            Array(final.map(\.id).prefix(3))
                == [ids["Alpha one"], ids["Beta two"], ids["Link [[Target]]"]].compactMap { $0 })
    }

    @Test func undoKeepsTheTaskIdsToo() async throws {
        let fx = try LinkFixture(files: ["Old.md": "o\n", "Other.md": "- [ ] [[Old]]\n- [ ] Plain task\n"])
        try await fx.sync()
        let other = try #require(try await fx.index.note(atPath: "Other.md"))
        let before = try await fx.index.tasks(inNote: other.id).map(\.id)
        let receipt = try await fx.perform(try await fx.refactor.planRename("Old.md", to: "New.md"))
        let undone = try fx.refactor.undo(receipt)
        try await fx.indexer.recordRewrites(undone)
        for move in undone.moves { try await fx.indexer.recordMove(from: move.from, to: move.to) }
        try await fx.sync()
        let after = try await fx.index.tasks(inNote: other.id)
        #expect(after.map(\.id) == before)
        #expect(after[0].task.text == "[[Old]]")
        #expect(undone.moves.map(\.to) == ["Old.md"])
    }

    @Test func aFolderMoveRefusesNotesThatAppearedAfterThePlan() async throws {
        let fx = try LinkFixture(files: ["A/One.md": "1\n", "Target.md": "t\n"])
        try await fx.sync()
        let plan = try await fx.refactor.planMove(from: "A", to: "X/A")
        #expect(plan.movedFolderNotes["A"] == ["A/One.md"])
        try fx.env.write("A/New.md", "[t](../Target.md)\n")
        let before = try fx.contents()
        #expect(throws: LinkRefactorError.planChanged("A")) { try fx.refactor.apply(plan) }
        #expect(try fx.contents() == before)
    }

    @Test func aFolderMoveIsNotPlannedWhileANoteInItIsNotIndexed() async throws {
        let fx = try LinkFixture(files: ["A/One.md": "1\n"])
        try await fx.sync()
        try fx.env.write("A/Unindexed.md", "[t](../Target.md)\n")
        await #expect(throws: LinkRefactorError.planChanged("A")) {
            try await fx.refactor.planMove(from: "A", to: "X/A")
        }
    }

    @Test func aPipeInANewNameDoesNotBreakATable() async throws {
        let table = "| Name | Link |\n| --- | --- |\n| a | [x](Old.md) |\n\n| [y](<Old.md>) |\n| --- |\n| b |\n"
        let fx = try LinkFixture(files: ["Old.md": "o\n", "Other.md": table])
        try await fx.sync()
        try await fx.perform(try await fx.refactor.planRename("Old.md", to: "New|1.md"))
        #expect(
            try fx.text("Other.md")
                == "| Name | Link |\n| --- | --- |\n| a | [x](New%7C1.md) |\n\n| [y](<New%7C1.md>) |\n| --- |\n| b |\n")
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test func aRelativePathIsTheLastResortWhenNoNameSpellingFindsTheNote() async throws {
        let fx = try LinkFixture(files: [
            "Old.md": "o\n", "Sub/New.md": "n\n", "Sub/Other.md": "[[Old]] ![[Old]]\n", "Root.md": "[[Old]]\n",
        ])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Old.md", to: "New.md")
        #expect(plan.warnings.isEmpty)
        try await fx.perform(plan)
        #expect(try fx.text("Sub/Other.md") == "[[../New]] ![[../New]]\n")
        // From the root the plain name is a tie, so it is a path from the root of the vault.
        #expect(try fx.text("Root.md") == "[[New]]\n" || fx.text("Root.md") == "[[./New]]\n")
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test func aFolderRenamedByLetterCaseOnlyGetsItsLinksInTheNewCase() async throws {
        let fx = try LinkFixture(files: [
            "Notes/A.md": "[[B]] [b](B.md)\n", "Notes/B.md": "b\n",
            "Other.md": "[[Notes/A]] [x](Notes/A.md) [[A]] [[notes/b#H|text]]\n",
        ])
        try await fx.sync()
        try await fx.perform(try await fx.refactor.planRename("Notes", to: "notes"))
        #expect(try fx.text("Other.md") == "[[notes/A]] [x](notes/A.md) [[A]] [[notes/B#H|text]]\n")
        #expect(try fx.text("notes/A.md") == "[[B]] [b](B.md)\n")
        #expect(try await fx.brokenLinks().isEmpty)
    }

    @Test(arguments: ["a%%b.md", "a`b.md", "a&amp;b.md", "a&b.md"])
    func namesThatReadDifferentlyInTheTextDoNotFailThePlan(_ name: String) async throws {
        let fx = try LinkFixture(files: [
            "Old.md": "o\n", "Other.md": "Code `x` and [[Old]] and `y` then [m](Old.md) and [n](<Old.md>) %% c %%\n",
        ])
        try await fx.sync()
        let plan = try await fx.refactor.planRename("Old.md", to: name)
        let wikiWritable = !name.contains("%%") && !name.contains("`")
        #expect(plan.warnings.map(\.kind) == (wikiWritable ? [] : [.cannotKeepLink]), "\(name)")
        try await fx.perform(plan)
        let note = try #require(try await fx.index.note(atPath: name))
        let links = try await fx.index.backlinks(to: note.id)
        // The Markdown links always point to the renamed note; the wikilink only when the name can be written in one.
        let markdownLinks = links.filter { $0.link.kind == .markdown }
        #expect(markdownLinks.count == 2, "\(name)")
        #expect(links.map(\.link.target).allSatisfy { $0 == name || $0 == "Old" || $0 + ".md" == name }, "\(name)")
        let text = try fx.text("Other.md")
        #expect(
            !text.contains("&amp;") || name.contains("&amp;") == false || text.contains("%26amp;"), "\(name): \(text)")
        #expect(text.contains("%%") && text.hasSuffix("%% c %%\n"), "\(name)")
    }
}
