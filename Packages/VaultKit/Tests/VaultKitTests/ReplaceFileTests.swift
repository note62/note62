import Foundation
import Testing

@testable import VaultKit

/// `Vault.replaceFile(_:at:ifBytesUnchangedFrom:)`: the replacement of an encrypted note (docs/16) happens only while
/// the file has the bytes that were read.
@Suite struct ReplaceFileTests {
    @Test func replacesAFileThatIsUnchanged() throws {
        try withVault { vault, folder in
            try folder.write("a.md.n62lock", "old")
            try vault.replaceFile(Data("new".utf8), at: "a.md.n62lock", ifBytesUnchangedFrom: Data("old".utf8))
            #expect(String(bytes: try folder.read("a.md.n62lock"), encoding: .utf8) == "new")
        }
    }

    @Test func aFileThatDiffersIsAConflictAndStaysAsItIs() throws {
        try withVault { vault, folder in
            try folder.write("a.md.n62lock", "synced")
            #expect(throws: VaultError.conflict("a.md.n62lock")) {
                try vault.replaceFile(Data("new".utf8), at: "a.md.n62lock", ifBytesUnchangedFrom: Data("old".utf8))
            }
            #expect(String(bytes: try folder.read("a.md.n62lock"), encoding: .utf8) == "synced")
        }
    }

    @Test func aWriterBetweenTheCheckAndThePublicationIsAConflictNotALoss() throws {
        try withVault { vault, folder in
            try folder.write("a.md.n62lock", "old")
            let prefix = vault.rootURL.path
            let url = folder.url.appendingPathComponent("a.md.n62lock")
            // The synchronization replaces the file after the check of the caller.
            AtomicFile.replaceHook.set(prefix: prefix, afterCheck: { try? Data("synced".utf8).write(to: url) })
            defer { AtomicFile.replaceHook.clear(prefix: prefix) }
            #expect(throws: VaultError.conflict("a.md.n62lock")) {
                try vault.replaceFile(Data("new".utf8), at: "a.md.n62lock", ifBytesUnchangedFrom: Data("old".utf8))
            }
            #expect(String(bytes: try folder.read("a.md.n62lock"), encoding: .utf8) == "synced")
        }
    }
}
