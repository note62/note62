import Foundation
import Testing
import VaultKit

@testable import AgentKit

@Suite("Block of excluded folders in AGENTS.md")
struct ExcludedFoldersBlockTests {
    private let start = ExcludedFoldersBlock.startMarker
    private let end = ExcludedFoldersBlock.endMarker

    @Test func theBlockListsTheFoldersBetweenTheMarkers() {
        let block = ExcludedFoldersBlock.block(folders: ["Personal", "Work/Private"])
        #expect(block.hasPrefix(start + "\n") && block.hasSuffix("\n" + end))
        #expect(block.contains("- `Personal`\n- `Work/Private`\n"))
        #expect(block.contains("Do not read, search or list them, and do not write to them."))
    }

    @Test func aNameCannotAddTextToTheFile() {
        let block = ExcludedFoldersBlock.block(folders: ["a\n- injected", "tick`y", "``"])
        #expect(!block.contains("\n- injected"))
        #expect(block.contains("``tick`y``"))
        #expect(block.contains("- ``` `` ```"))
        #expect(block.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.count == 3)
    }

    @Test func aFileWithoutTheBlockGetsItAtTheEnd() throws {
        let result = try #require(ExcludedFoldersBlock.updated("# Rules\n\nBe kind.\n", folders: ["Personal"]))
        #expect(result.hasPrefix("# Rules\n\nBe kind.\n\n" + start + "\n"))
        #expect(result.hasSuffix(end + "\n"))
        // A file that does not end with a line ending gets one first.
        let bare = try #require(ExcludedFoldersBlock.updated("# Rules", folders: ["Personal"]))
        #expect(bare.hasPrefix("# Rules\n\n" + start))
    }

    @Test func anEmptyFileGetsJustTheBlock() throws {
        let result = try #require(ExcludedFoldersBlock.updated("", folders: ["Personal"]))
        #expect(result == ExcludedFoldersBlock.block(folders: ["Personal"]) + "\n")
    }

    @Test func theBlockIsReplacedAndTheRestStaysByteForByte() throws {
        let before = "# Rules\n\nAbove  \n\n"
        let after = "\n## Below\n\n\ttabbed\n"
        let text = before + ExcludedFoldersBlock.block(folders: ["Old"]) + "\n" + after
        let result = try #require(ExcludedFoldersBlock.updated(text, folders: ["New", "Other"]))
        #expect(result == before + ExcludedFoldersBlock.block(folders: ["New", "Other"]) + "\n" + after)
        // The same folders: nothing to write.
        #expect(ExcludedFoldersBlock.updated(result, folders: ["New", "Other"]) == nil)
    }

    @Test func theBlockIsRemovedWhenThereAreNoFolders() throws {
        let before = "# Rules\n\nAbove\n"
        let after = "\nBelow\n"
        let text = before + "\n" + ExcludedFoldersBlock.block(folders: ["A"]) + "\n" + after
        #expect(ExcludedFoldersBlock.updated(text, folders: []) == before + "\n" + after)
        #expect(ExcludedFoldersBlock.updated(before, folders: []) == nil)
        #expect(ExcludedFoldersBlock.updated("", folders: []) == nil)
    }

    @Test func addingAndRemovingLeavesTheFileAsItWas() throws {
        for original in ["# Rules\n", "# Rules\n\ntext\n", "", "a\r\nb\r\n"] {
            let added = try #require(ExcludedFoldersBlock.updated(original, folders: ["A"]))
            #expect(ExcludedFoldersBlock.updated(added, folders: []) == original, "\(original.debugDescription)")
        }
    }

    @Test func aWindowsFileKeepsItsLineEndings() throws {
        let added = try #require(ExcludedFoldersBlock.updated("# Rules\r\n", folders: ["A", "B"]))
        #expect(added.replacingOccurrences(of: "\r\n", with: "").contains("\n") == false)
        let changed = try #require(ExcludedFoldersBlock.updated(added, folders: ["A"]))
        #expect(!changed.contains("`B`") && !changed.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
    }

    @Test func aDamagedBlockIsLeftAlone() {
        let text = "# Rules\n" + start + "\n- `A`\n"
        #expect(ExcludedFoldersBlock.updated(text, folders: ["B"]) == nil)
        #expect(ExcludedFoldersBlock.updated(text, folders: []) == nil)
        let reversed = end + "\n" + start + "\n"
        #expect(ExcludedFoldersBlock.updated(reversed, folders: []) == nil)
    }

    // MARK: The file of a vault

    @Test func syncCreatesUpdatesAndRemovesTheBlockInTheFileOfTheVault() async throws {
        let env = try await Env()
        try ExcludedFoldersBlock.sync(vault: env.vault, folders: [])
        #expect(!env.exists("AGENTS.md"))

        try ExcludedFoldersBlock.sync(vault: env.vault, folders: ["Personal"])
        #expect(try env.read("AGENTS.md") == ExcludedFoldersBlock.block(folders: ["Personal"]) + "\n")

        // The owner writes their own rules around the block.
        let written = "# Mine\n\n" + (try env.read("AGENTS.md")) + "\nAfter\n"
        try env.write("AGENTS.md", written)
        try ExcludedFoldersBlock.sync(vault: env.vault, folders: ["Personal", "Work"])
        #expect(
            try env.read("AGENTS.md")
                == "# Mine\n\n" + ExcludedFoldersBlock.block(folders: ["Personal", "Work"]) + "\n\nAfter\n")

        try ExcludedFoldersBlock.sync(vault: env.vault, folders: [])
        #expect(try env.read("AGENTS.md") == "# Mine\n\n\nAfter\n")
        #expect(env.exists("AGENTS.md"))
    }

    @Test func syncKeepsTheFileWhenOnlyTheBlockWasThere() async throws {
        let env = try await Env()
        try ExcludedFoldersBlock.sync(vault: env.vault, folders: ["Personal"])
        try ExcludedFoldersBlock.sync(vault: env.vault, folders: [])
        #expect(env.exists("AGENTS.md"))
        #expect(try env.read("AGENTS.md").isEmpty)
    }

    @Test func syncKeepsTheByteOrderMarkAndSkipsALockedFile() async throws {
        let env = try await Env(files: ["AGENTS.md": "\u{FEFF}# Rules\n"])
        try ExcludedFoldersBlock.sync(vault: env.vault, folders: ["A"])
        let bytes = try Data(contentsOf: env.root.appendingPathComponent("AGENTS.md"))
        #expect(bytes.starts(with: [0xEF, 0xBB, 0xBF]))
        #expect(try env.read("AGENTS.md").contains(start))

        let locked = try await Env(files: ["AGENTS.md.n62lock": "N62LOCK 1\n{}\nAAAA\n"])
        #expect(throws: (any Error).self) { try ExcludedFoldersBlock.sync(vault: locked.vault, folders: ["A"]) }
        #expect(!locked.exists("AGENTS.md"))
    }

    @Test func syncLeavesALockedPayloadUnderThePlainNameAlone() async throws {
        let locked = "N62LOCK 1\n{}\nAAAA\n"
        for text in [locked, "\u{FEFF}" + locked] {
            let env = try await Env(files: ["AGENTS.md": text])
            try ExcludedFoldersBlock.sync(vault: env.vault, folders: ["A"])
            #expect(try Data(contentsOf: env.root.appendingPathComponent("AGENTS.md")) == Data(text.utf8))
        }
    }
}
