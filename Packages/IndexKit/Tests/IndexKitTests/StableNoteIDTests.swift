import Foundation
import MarkdownKit
import Testing
import VaultKit

@testable import IndexKit

/// The IDs the app writes (docs/02, "Stable note ID"): derived from the path when a note has none, from the old ID and
/// the path for a copy, so that two devices that save the same file write the same bytes.
struct StableNoteIDTests {
    @Test func version5FollowsTheStandard() {
        // RFC 9562, appendix A.4: the DNS namespace and "www.example.com".
        let dns = UUID(uuidString: "6ba7b810-9dad-11d1-80b4-00c04fd430c8")!
        #expect(
            StableNoteID.version5("www.example.com", in: dns).uuidString.lowercased()
                == "2ed6657d-e927-568b-95e1-2665a8aea6a2")
    }

    @Test func derivedIDsDependOnThePathOnly() {
        let one = StableNoteID.derived(path: "Inbox/Plan.md")
        #expect(one == StableNoteID.derived(path: "Inbox/Plan.md"))
        // The same path in NFD is the same note.
        #expect(one == StableNoteID.derived(path: "Inbox/Plan.md".decomposedStringWithCanonicalMapping))
        #expect(one != StableNoteID.derived(path: "Inbox/plan.md"))
        let old = UUID()
        #expect(
            StableNoteID.derived(replacing: old, path: "a.md") == StableNoteID.derived(replacing: old, path: "a.md"))
        #expect(StableNoteID.derived(replacing: old, path: "a.md") != StableNoteID.derived(path: "a.md"))
    }

    @Test func theNoteWhosePathSortsFirstKeepsTheID() {
        let id = UUID()
        #expect(StableNoteID.resolving(id, path: "a.md", holders: ["a.md", "b.md"]) == id)
        #expect(
            StableNoteID.resolving(id, path: "b.md", holders: ["a.md", "b.md"])
                == StableNoteID.derived(replacing: id, path: "b.md"))
        #expect(StableNoteID.resolving(id, path: "b.md", holders: []) == id)
        // By bytes: upper case first.
        #expect(StableNoteID.resolving(id, path: "a.md", holders: ["B.md"]) != id)
    }

    @Test func twoSessionsWriteTheSameBytes() {
        let text = "---\ntitle: Plan\n---\n# Plan\n"
        let first = StableNoteID.applying(StableNoteID.candidate(for: text, path: "Plan.md"), to: text)
        let second = StableNoteID.applying(StableNoteID.candidate(for: text, path: "Plan.md"), to: text)
        #expect(first == second)
        #expect(first != text)
        #expect(StableNoteID.candidate(for: first, path: "Other.md") == StableNoteID.derived(path: "Plan.md"))
    }

    /// A note saved at `P` (with the ID derived from `P`) moves to `R`; a new note without an ID appears at `P` and
    /// would take the same derived ID. The duplicate rule settles it the same way on every device.
    @Test func aPathIDOfAMovedNoteIsSettledByTheDuplicateRule() async throws {
        let env = try TestVault()
        let index = try env.openIndex()
        let indexer = VaultIndexer(vault: env.vault, index: index)
        for (old, new) in [("P.md", "R.md"), ("P.md", "A.md")] {
            let saved = StableNoteID.applying(StableNoteID.derived(path: old), to: "Moved\n")
            try env.write(new, saved)
            try env.write(old, "New\n")
            try await indexer.sync()
            let candidate = StableNoteID.candidate(for: "New\n", path: old)
            #expect(candidate == StableNoteID.derived(path: old))
            let holders = try await index.notes(stableID: candidate).map(\.path)
            #expect(holders == [new])
            let resolved = StableNoteID.resolving(candidate, path: old, holders: holders)
            let moved = StableNoteID.resolving(candidate, path: new, holders: holders + [old])
            if new < old {
                // The moved note sorts first and keeps the ID; the new note takes another one.
                #expect(resolved == StableNoteID.derived(replacing: candidate, path: old))
                #expect(moved == candidate)
            } else {
                // The new note sorts first: it keeps the ID, and the moved note gets a new one on its next save.
                #expect(resolved == candidate)
                #expect(moved == StableNoteID.derived(replacing: candidate, path: new))
            }
            #expect(resolved != moved)
            try env.remove(new)
            try env.remove(old)
            try await indexer.sync()
        }
    }
}
