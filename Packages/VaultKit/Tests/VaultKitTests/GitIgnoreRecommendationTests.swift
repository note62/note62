import Foundation
import Testing

@testable import VaultKit

@Suite struct GitIgnoreRecommendationTests {
    @Test func aMissingFileIsCreatedWithEveryRecommendedLine() throws {
        try withVault { vault, folder in
            #expect(vault.gitIgnoreState() == .absent)
            try vault.applyRecommendedGitIgnore()
            let text = String(data: try folder.read(".gitignore"), encoding: .utf8) ?? ""
            #expect(text.hasPrefix(GitIgnoreRecommendation.header + "\n"))
            for line in GitIgnoreRecommendation.lines { #expect(text.contains(line + "\n")) }
            #expect(vault.gitIgnoreState() == .complete)
        }
    }

    @Test func anExistingFileKeepsEverythingAndOnlyGetsTheMissingLines() throws {
        try withVault { vault, folder in
            let mine = "# mine\nbuild/\n.trash\n.n62tmp-*/\n.DS_Store  \n  .note62/lock-keys/\n/.n62tmp-*\n*.log"
            try folder.write(".gitignore", mine)
            guard case .incomplete(let missing) = vault.gitIgnoreState() else {
                Issue.record("expected an incomplete file")
                return
            }
            // Another spelling is another line: nothing is interpreted, so the recommended line is added.
            #expect(missing.contains(".trash/"))
            #expect(!missing.contains(".DS_Store"))
            #expect(missing.contains(".n62tmp-*"))
            #expect(missing.contains(".note62/lock-keys/"))  // indented: another pattern for Git
            try vault.applyRecommendedGitIgnore()
            let text = String(data: try folder.read(".gitignore"), encoding: .utf8) ?? ""
            #expect(text.hasPrefix(mine + "\n\n" + GitIgnoreRecommendation.header + "\n"))
            #expect(text.components(separatedBy: ".DS_Store").count == 2)
            #expect(vault.gitIgnoreState() == .complete)
        }
    }

    @Test func aCompleteFileIsNotTouched() throws {
        try withVault { vault, folder in
            try vault.applyRecommendedGitIgnore()
            let old = Date(timeIntervalSince1970: 1_000_000_000)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.path(".gitignore"))
            let state = try vault.applyRecommendedGitIgnore()
            #expect(state == .complete)
            let attributes = try FileManager.default.attributesOfItem(atPath: folder.path(".gitignore"))
            #expect(attributes[.modificationDate] as? Date == old)
        }
    }

    @Test func theLineEndingOfTheFileIsKept() {
        let result = GitIgnoreRecommendation.appending(to: "a\r\nb\r\n")
        #expect(result?.hasPrefix("a\r\nb\r\n\r\n" + GitIgnoreRecommendation.header + "\r\n") == true)
        #expect(result?.replacingOccurrences(of: "\r\n", with: "").contains("\n") == false)
    }

    @Test func aHeaderThatIsThereAlreadyIsNotRepeated() {
        let text = GitIgnoreRecommendation.header + "\n.trash/\n"
        let result = GitIgnoreRecommendation.appending(to: text) ?? ""
        #expect(result.components(separatedBy: GitIgnoreRecommendation.header).count == 2)
    }

    @Test func aFileThatCannotBeReadAsTextIsNeverOffered() throws {
        try withVault { vault, folder in
            try folder.writeData(".gitignore", Data([0xFF, 0xFE, 0x00, 0xC3]))
            #expect(vault.gitIgnoreState() == .unreadable)
            try vault.applyRecommendedGitIgnore()
            #expect(try folder.read(".gitignore") == Data([0xFF, 0xFE, 0x00, 0xC3]))
        }
    }

    @Test func aLinkIsNeverFollowedOrReplaced() throws {
        try withVault { vault, folder in
            try folder.write("elsewhere", "x\n")
            try folder.symlink(".gitignore", to: folder.path("elsewhere"))
            #expect(vault.gitIgnoreState() == .unreadable)
            try vault.applyRecommendedGitIgnore()
            #expect(try folder.read("elsewhere") == Data("x\n".utf8))
        }
    }

    @Test func theRecommendationVersionsWhatAPersonChoseAndNothingElse() {
        let lines = Set(GitIgnoreRecommendation.lines)
        for versioned in [
            ".note62/vault.json", ".note62/settings.json", ".note62/favorites.json", ".note62/views/",
            ".note62/themes/",
        ] {
            #expect(!lines.contains(versioned))
            #expect(!lines.contains(".note62/"))
        }
        #expect(lines.contains(".trash/"))
        #expect(lines.contains(".note62/lock-keys/"))
        #expect(lines.contains(".note62/lock-erased/"))
    }
}
