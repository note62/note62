import Foundation
import Testing

@testable import VaultKit

/// `Vault.moveToTrash(_:ifUnchangedFrom:)`: trashes a note only while it is what the caller saw.
@Suite struct ConditionalTrashTests {
    @Test func trashesAnUnchangedNote() throws {
        try withVault { vault, folder in
            try vault.writeNote("one\n", to: "a.md")
            let target = try vault.moveToTrash("a.md", ifUnchangedFrom: "one")
            #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("a.md").path))
            #expect(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent(target).path))
        }
    }

    @Test func aNoteThatChangedIsPutBackAndReportedAsAConflict() throws {
        try withVault { vault, folder in
            try vault.writeNote("newer\n", to: "a.md")
            #expect(throws: VaultError.conflict("a.md")) {
                try vault.moveToTrash("a.md", ifUnchangedFrom: "older")
            }
            #expect(try String(bytes: folder.read("a.md"), encoding: .utf8) == "newer\n")
            let trash = folder.url.appendingPathComponent(Vault.trashFolderName).appendingPathComponent("a.md")
            #expect(!FileManager.default.fileExists(atPath: trash.path))
        }
    }

    @Test func aMissingNoteIsNotFound() throws {
        try withVault { vault, _ in
            #expect(throws: VaultError.notFound("a.md")) {
                try vault.moveToTrash("a.md", ifUnchangedFrom: "x")
            }
        }
    }

    @Test func lineEndingsDoNotCountAsAChange() throws {
        try withVault { vault, folder in
            try Data("one\r\ntwo".utf8).write(to: folder.url.appendingPathComponent("a.md"))
            _ = try vault.moveToTrash("a.md", ifUnchangedFrom: "one\ntwo\n")
            #expect(!FileManager.default.fileExists(atPath: folder.url.appendingPathComponent("a.md").path))
        }
    }
}

@Suite struct ActualPathTests {
    private func fileNumber(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? Int
    }

    @Test func aPathIsSpelledAsTheDirectoryHasItOnlyForTheSameFile() throws {
        try withVault { vault, folder in
            try vault.writeNote("x\n", to: "Notes/Plan.md")
            #expect(vault.actualPath(of: "Notes/Plan.md") == "Notes/Plan.md")
            let other = vault.actualPath(of: "notes/plan.md")
            #expect(other == "notes/plan.md" || other == "Notes/Plan.md")
            // Whatever the volume is: the result is never another file than the given path leads to.
            let given = fileNumber(folder.url.appendingPathComponent("notes/plan.md"))
            if let given {
                #expect(given == fileNumber(folder.url.appendingPathComponent(other)))
            } else {
                #expect(other == "notes/plan.md")
            }
        }
    }

    @Test func aMissingNoteInAFolderOfAnotherSpellingFollowsTheFolderOnlyWhenItIsTheSame() throws {
        try withVault { vault, folder in
            try vault.createDirectory(at: "Notes")
            let other = vault.actualPath(of: "notes/new.md")
            let sameFolder = fileNumber(folder.url.appendingPathComponent("notes")) != nil
            #expect(other == (sameFolder ? "Notes/new.md" : "notes/new.md"))
        }
    }
}
