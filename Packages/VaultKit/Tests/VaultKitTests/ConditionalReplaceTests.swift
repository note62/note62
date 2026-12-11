import Foundation
import Testing

@testable import VaultKit

/// `Vault.replaceNote(_:at:ifUnchangedFrom:)`: replaces a note only while it is what the caller saw.
@Suite struct ConditionalReplaceTests {
    private func text(_ folder: TempFolder, _ path: String) throws -> String {
        try String(bytes: folder.read(path), encoding: .utf8) ?? ""
    }

    private func leftovers(_ folder: TempFolder) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
            .filter { $0.hasPrefix(TemporaryFile.prefix) }
    }

    /// Runs `body` with `change` as the concurrent writer between the first check and the publication.
    private func withWriter<T>(
        _ vault: Vault, withoutExchange: Bool = false, change: @escaping @Sendable () -> Void,
        afterExchange: (@Sendable () -> Void)? = nil, run body: () throws -> T
    ) rethrows -> T {
        let prefix = vault.rootURL.path
        AtomicFile.replaceHook.set(
            prefix: prefix, afterCheck: change, withoutExchange: withoutExchange, afterExchange: afterExchange)
        defer { AtomicFile.replaceHook.clear(prefix: prefix) }
        return try body()
    }

    @Test func replacesAnUnchangedNoteKeepingTheTextExactly() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\r\ntwo\r\n")
            // Line endings and the final newline do not count as a change.
            try vault.replaceNote("\u{FEFF}new\r\ntext\r\n\r\n", at: "a.md", ifUnchangedFrom: "one\ntwo")
            #expect(Array(try folder.read("a.md")) == Array("\u{FEFF}new\r\ntext\r\n\r\n".utf8))
            #expect(try leftovers(folder).isEmpty)
        }
    }

    @Test func keepsTheModeOfTheNote() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            chmod(folder.path("a.md"), 0o640)
            try vault.replaceNote("two\n", at: "a.md", ifUnchangedFrom: "one\n")
            var info = stat()
            #expect(stat(folder.path("a.md"), &info) == 0)
            #expect(info.st_mode & 0o777 == 0o640)
        }
    }

    @Test func aDifferentNoteIsAConflictAndNothingIsWritten() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "typed by the user\n")
            #expect(throws: VaultError.conflict("a.md")) {
                try vault.replaceNote("agent\n", at: "a.md", ifUnchangedFrom: "one\n")
            }
            #expect(try text(folder, "a.md") == "typed by the user\n")
            #expect(try leftovers(folder).isEmpty)
        }
    }

    @Test func aRewriteBetweenTheCheckAndTheWriteIsAConflictAndSurvives() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            let file = folder.path("a.md")
            // Another writer publishes a whole new file (a new inode, like every atomic save) after the check.
            let result = withWriter(
                vault,
                change: {
                    try? "other writer\n".write(toFile: file, atomically: true, encoding: .utf8)
                },
                run: { Result { try vault.replaceNote("agent\n", at: "a.md", ifUnchangedFrom: "one\n") } }
            )
            #expect(throws: VaultError.conflict("a.md")) { try result.get() }
            #expect(try text(folder, "a.md") == "other writer\n")
            #expect(try leftovers(folder).isEmpty)
        }
    }

    @Test func anInPlaceChangeBetweenTheCheckAndTheWriteIsAConflictAndSurvives() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            let file = folder.path("a.md")
            let result = withWriter(
                vault,
                change: {
                    try? Data("typed in place\n".utf8).write(to: URL(fileURLWithPath: file))
                },
                run: { Result { try vault.replaceNote("agent\n", at: "a.md", ifUnchangedFrom: "one\n") } }
            )
            #expect(throws: VaultError.conflict("a.md")) { try result.get() }
            #expect(try text(folder, "a.md") == "typed in place\n")
            #expect(try leftovers(folder).isEmpty)
        }
    }

    @Test func aNoteRemovedBetweenTheCheckAndTheWriteIsAConflictAndStaysRemoved() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            let file = folder.path("a.md")
            let result = withWriter(
                vault, change: { try? FileManager.default.removeItem(atPath: file) },
                run: { Result { try vault.replaceNote("agent\n", at: "a.md", ifUnchangedFrom: "one\n") } })
            #expect(throws: VaultError.conflict("a.md")) { try result.get() }
            #expect(!folder.exists("a.md"))
            #expect(try leftovers(folder).isEmpty)
        }
    }

    @Test func withoutAnExchangeAChangeBeforeTheLastCheckIsStillAConflict() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            let file = folder.path("a.md")
            let result = withWriter(
                vault, withoutExchange: true,
                change: { try? "other writer\n".write(toFile: file, atomically: true, encoding: .utf8) },
                run: { Result { try vault.replaceNote("agent\n", at: "a.md", ifUnchangedFrom: "one\n") } }
            )
            #expect(throws: VaultError.conflict("a.md")) { try result.get() }
            #expect(try text(folder, "a.md") == "other writer\n")
            #expect(try leftovers(folder).isEmpty)
        }
    }

    @Test func withoutAnExchangeAnUnchangedNoteIsReplaced() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            try withWriter(
                vault, withoutExchange: true, change: {},
                run: { try vault.replaceNote("agent\n", at: "a.md", ifUnchangedFrom: "one\n") })
            #expect(try text(folder, "a.md") == "agent\n")
            #expect(try leftovers(folder).isEmpty)
        }
    }

    @Test func aSymbolicLinkIsNeverFollowed() throws {
        try withVault { vault, folder in
            try folder.write("target.md", "one\n")
            try folder.symlink("link.md", to: folder.path("target.md"))
            #expect(throws: VaultError.self) {
                try vault.replaceNote("agent\n", at: "link.md", ifUnchangedFrom: "one\n")
            }
            #expect(try text(folder, "target.md") == "one\n")
            let destination = try FileManager.default.destinationOfSymbolicLink(atPath: folder.path("link.md"))
            #expect(destination.hasSuffix("target.md"))

            try folder.mkdir("real")
            try folder.write("real/b.md", "one\n")
            try folder.symlink("dir", to: folder.path("real"))
            #expect(throws: VaultError.symbolicLink("dir/b.md")) {
                try vault.replaceNote("agent\n", at: "dir/b.md", ifUnchangedFrom: "one\n")
            }
            #expect(try text(folder, "real/b.md") == "one\n")
            #expect(try leftovers(folder).isEmpty)
        }
    }

    @Test func aLockedNoteHasNoPlainFileToReplace() throws {
        try withVault { vault, folder in
            try folder.write("Secret.md.n62lock", "N62LOCK 1\n")
            #expect(throws: VaultError.notFound("Secret.md")) {
                try vault.replaceNote("plain\n", at: "Secret.md", ifUnchangedFrom: "")
            }
            #expect(!folder.exists("Secret.md"))
            #expect(try text(folder, "Secret.md.n62lock") == "N62LOCK 1\n")
        }
    }

    @Test func aMissingNoteAndAFolderAreNotReplaced() throws {
        try withVault { vault, folder in
            #expect(throws: VaultError.notFound("b.md")) {
                try vault.replaceNote("x", at: "b.md", ifUnchangedFrom: "")
            }
            try folder.mkdir("dir")
            #expect(throws: VaultError.invalidPath("dir")) {
                try vault.replaceNote("x", at: "dir", ifUnchangedFrom: "")
            }
        }
    }

    @Test func aPathInAnotherCaseKeepsTheNameOfTheNote() throws {
        try withVault { vault, folder in
            try folder.write("Note.md", "one\n")
            let caseInsensitive = folder.exists("note.md")
            if caseInsensitive {
                try vault.replaceNote("two\n", at: "note.md", ifUnchangedFrom: "one\n")
                #expect(try text(folder, "Note.md") == "two\n")
            } else {
                // Another name on a case-sensitive file system: there is nothing to replace.
                #expect(throws: VaultError.notFound("note.md")) {
                    try vault.replaceNote("two\n", at: "note.md", ifUnchangedFrom: "one\n")
                }
                #expect(try text(folder, "Note.md") == "one\n")
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path).sorted()
            #expect(names == [".note62", "Note.md"])
        }
    }

    @Test func canonicallyEquivalentTextIsStillAChange() throws {
        try withVault { vault, folder in
            let composed = "caf\u{E9}\n"
            let decomposed = "cafe\u{301}\n"
            #expect(composed == decomposed)  // Swift's String equality ignores the difference
            try folder.write("a.md", decomposed)
            #expect(throws: VaultError.conflict("a.md")) {
                try vault.replaceNote("agent\n", at: "a.md", ifUnchangedFrom: composed)
            }
            #expect(Array(try folder.read("a.md")) == Array(decomposed.utf8))
        }
    }

    @Test func aFailedPutBackKeepsTheOtherWritersFile() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            let file = folder.path("a.md")
            // Writer 1 changes the note after the check; the new content is then removed before the file can be
            // exchanged back. The only copy of writer 1's text is the temporary file, which must stay.
            let result = withWriter(
                vault,
                change: { try? "writer one\n".write(toFile: file, atomically: true, encoding: .utf8) },
                afterExchange: { try? FileManager.default.removeItem(atPath: file) },
                run: { Result { try vault.replaceNote("agent\n", at: "a.md", ifUnchangedFrom: "one\n") } })
            #expect(throws: (any Error).self) { try result.get() }
            let kept = try leftovers(folder)
            #expect(kept.count == 1)
            #expect(try text(folder, kept[0]) == "writer one\n")
        }
    }

    @Test func aWriterBetweenTheTwoExchangesIsNotRemoved() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            let file = folder.path("a.md")
            let result = withWriter(
                vault,
                change: { try? "writer one\n".write(toFile: file, atomically: true, encoding: .utf8) },
                afterExchange: { try? "writer two\n".write(toFile: file, atomically: true, encoding: .utf8) },
                run: { Result { try vault.replaceNote("agent\n", at: "a.md", ifUnchangedFrom: "one\n") } })
            #expect(throws: (any Error).self) { try result.get() }
            #expect(try text(folder, "a.md") == "writer one\n")
            let kept = try leftovers(folder)
            #expect(kept.count == 1)
            #expect(try text(folder, kept[0]) == "writer two\n")
        }
    }
}
