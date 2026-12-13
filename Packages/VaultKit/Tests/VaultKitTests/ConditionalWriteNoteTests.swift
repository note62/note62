import Foundation
import Testing

@testable import VaultKit

/// `Vault.writeNote(_:to:ifUnchangedFrom:)`: the save of an editor, which must not overwrite a change it has not seen.
@Suite struct ConditionalWriteNoteTests {
    @Test func writesTheTextOverAnUnchangedNoteInItsForm() throws {
        try withVault { vault, folder in
            // The file is stored the way another editor wrote it; the editor knows it without the BOM.
            try folder.write("a.md", "\u{FEFF}one\r\ntwo\r\n")
            let written = try vault.writeNote("one\r\ntwo\r\nthree", to: "a.md", ifUnchangedFrom: "one\r\ntwo\r\n")
            // The returned text is the normalized one, the file keeps its BOM and CRLF (issue 252).
            #expect(written == "one\ntwo\nthree\n")
            #expect(try folder.read("a.md") == Data("\u{FEFF}one\r\ntwo\r\nthree\r\n".utf8))
        }
    }

    @Test func aChangedNoteIsAConflictAndStaysAsItIs() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "theirs\n")
            #expect(throws: VaultError.conflict("a.md")) {
                try vault.writeNote("mine\n", to: "a.md", ifUnchangedFrom: "one\n")
            }
            #expect(try folder.read("a.md") == Data("theirs\n".utf8))
        }
    }

    /// A rewrite that only recomposes characters is a change (the comparison is by bytes).
    @Test func aChangeOfNormalizationFormIsAConflict() throws {
        try withVault { vault, folder in
            let composed = "caf\u{E9}\n"
            let decomposed = "cafe\u{301}\n"
            try folder.write("a.md", decomposed)
            #expect(throws: VaultError.conflict("a.md")) {
                try vault.writeNote("mine\n", to: "a.md", ifUnchangedFrom: composed)
            }
        }
    }

    @Test func aNoteThatWasRemovedIsCreatedAgain() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            try FileManager.default.removeItem(atPath: folder.path("a.md"))
            try vault.writeNote("typed\n", to: "a.md", ifUnchangedFrom: "one\n")
            #expect(try folder.read("a.md") == Data("typed\n".utf8))
        }
    }

    @Test func aMissingNoteInAMissingFolderIsCreatedWithItsFolder() throws {
        try withVault { vault, folder in
            try vault.writeNote("typed\n", to: "new/a.md", ifUnchangedFrom: "one\n")
            #expect(try folder.read("new/a.md") == Data("typed\n".utf8))
        }
    }

    @Test func aNoteThatIsLockedIsNotWrittenAsPlainText() throws {
        try withVault { vault, folder in
            try folder.write("a.md" + Vault.lockedSuffix, "encrypted")
            #expect(throws: VaultError.alreadyExists("a.md")) {
                try vault.writeNote("typed\n", to: "a.md", ifUnchangedFrom: "one\n")
            }
            #expect(!FileManager.default.fileExists(atPath: folder.path("a.md")))
        }
    }

    @Test func aFolderInPlaceOfTheNoteIsNotReplaced() throws {
        try withVault { vault, folder in
            try FileManager.default.createDirectory(
                atPath: folder.path("a.md"), withIntermediateDirectories: false)
            #expect(throws: VaultError.invalidPath("a.md")) {
                try vault.writeNote("typed\n", to: "a.md", ifUnchangedFrom: "one\n")
            }
            var isFolder: ObjCBool = false
            #expect(FileManager.default.fileExists(atPath: folder.path("a.md"), isDirectory: &isFolder))
            #expect(isFolder.boolValue)
        }
    }

    @Test func aLinkInPlaceOfTheNoteIsNotFollowed() throws {
        try withVault { vault, folder in
            try folder.write("target.md", "target\n")
            try FileManager.default.createSymbolicLink(
                atPath: folder.path("a.md"), withDestinationPath: folder.path("target.md"))
            #expect(throws: (any Error).self) {
                try vault.writeNote("typed\n", to: "a.md", ifUnchangedFrom: "target\n")
            }
            #expect(try folder.read("target.md") == Data("target\n".utf8))
        }
    }

    /// The echo of the write is recognized as the app's own, like the one of `writeNote(_:to:)`.
    @Test func theWriteIsRecordedAsOwn() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            try vault.writeNote("two\n", to: "a.md", ifUnchangedFrom: "one\n")
            #expect(vault.ownWrites.contains("two\n", at: "a.md"))
        }
    }

    @Test func aChangeAfterTheFirstCheckIsNotOverwritten() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\n")
            let prefix = vault.rootURL.path
            let path = folder.path("a.md")
            AtomicFile.replaceHook.set(
                prefix: prefix,
                afterCheck: { try? Data("theirs\n".utf8).write(to: URL(fileURLWithPath: path)) })
            defer { AtomicFile.replaceHook.clear(prefix: prefix) }
            #expect(throws: VaultError.conflict("a.md")) {
                try vault.writeNote("mine\n", to: "a.md", ifUnchangedFrom: "one\n")
            }
            #expect(try folder.read("a.md") == Data("theirs\n".utf8))
        }
    }

    /// A writer that changes only the form of the file (BOM, CRLF) after the first read: its form is not taken back.
    @Test func aChangeOfOnlyTheFormAfterTheFirstCheckIsKept() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "one\ntwo\n")
            let prefix = vault.rootURL.path
            let path = folder.path("a.md")
            AtomicFile.replaceHook.set(
                prefix: prefix,
                afterCheck: {
                    try? Data("\u{FEFF}one\r\ntwo\r\n".utf8).write(to: URL(fileURLWithPath: path))
                })
            defer { AtomicFile.replaceHook.clear(prefix: prefix) }
            try vault.writeNote("one\nTWO\n", to: "a.md", ifUnchangedFrom: "one\ntwo\n")
            let after = try folder.read("a.md")
            #expect(after == Data("\u{FEFF}one\r\nTWO\r\n".utf8))
        }
    }

    @Test func readingAnoteTellsAboutTheBOM() throws {
        try withVault { vault, folder in
            try folder.write("a.md", "\u{FEFF}one\r\n")
            try folder.write("b.md", "one\r\n")
            let withBOM = try vault.readNoteKeepingBOM(at: "a.md")
            #expect(withBOM.text == "one\r\n")
            #expect(withBOM.hasBOM)
            let without = try vault.readNoteKeepingBOM(at: "b.md")
            #expect(without.text == "one\r\n")
            #expect(!without.hasBOM)
        }
    }
}
