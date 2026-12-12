import Foundation
import Testing

@testable import VaultKit

/// The record of the app's own writes (issue 132): what the watcher reports back is recognized by the hash of the
/// text.
@Suite struct OwnWritesTests {
    @Test func everyWayOfWritingANoteIsRecorded() throws {
        try withVault { vault, folder in
            try vault.writeNote("one", to: "A.md")
            #expect(vault.ownWrites.contains("one\n", at: "A.md"))
            try vault.replaceNote("one\r\ntwo\r\n", at: "A.md")
            #expect(vault.ownWrites.contains("one\ntwo\n", at: "A.md"))
            try vault.replaceNote("\u{FEFF}three\n", at: "A.md", ifUnchangedFrom: "one\ntwo\n")
            #expect(vault.ownWrites.contains("three\n", at: "A.md"))
            #expect(!vault.ownWrites.contains("three\n", at: "B.md"))
            _ = folder
        }
    }

    @Test func aLookupDoesNotUseTheRecordUp() {
        let writes = OwnWrites()
        writes.record("one\n", at: "A.md")
        #expect(writes.contains("one", at: "A.md"))
        #expect(writes.contains("one\n", at: "A.md"))
        writes.forget("A.md")
        #expect(!writes.contains("one\n", at: "A.md"))
    }

    @Test func aWriteIsForgottenAfterItsLifetime() {
        let clock = Clock()
        let writes = OwnWrites(lifetime: 10, now: { clock.now })
        writes.record("one\n", at: "A.md")
        clock.now = clock.now.addingTimeInterval(9)
        #expect(writes.contains("one\n", at: "A.md"))
        clock.now = clock.now.addingTimeInterval(2)
        #expect(!writes.contains("one\n", at: "A.md"))
    }

    @Test func aRecomposedCharacterIsAnotherText() {
        let writes = OwnWrites()
        writes.record("cafe\u{301}\n", at: "A.md")
        #expect(!writes.contains("caf\u{E9}\n", at: "A.md"))
    }

    private final class Clock: @unchecked Sendable {
        var now = Date()
    }
}
