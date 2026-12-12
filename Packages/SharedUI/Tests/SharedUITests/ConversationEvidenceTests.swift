import Testing

@testable import SharedUI

/// Which protected notes touch a conversation (docs/16): everything that cannot be told is "affected".
@Suite struct ConversationEvidenceTests {
    private func evidence(_ paths: [String], openEnded: Bool = false) -> ConversationEvidence {
        var value = ConversationEvidence()
        value.add(contentsOf: paths)
        value.isOpenEnded = openEnded
        return value
    }

    private let everythingExists: (String) -> Bool = { _ in true }

    private func affected(
        _ value: ConversationEvidence, protected: Set<String>, started: Set<String> = [],
        exists: (String) -> Bool = { _ in true }
    ) -> Bool {
        value.isAffected(protected: protected, started: ProtectionDigest.set(started), exists: exists)
    }

    @Test func aProtectedNoteOfTheListAffectsTheConversation() {
        let value = evidence(["Garden.md", "Work/Plan.md"])
        #expect(affected(value, protected: ["Garden.md.n62lock"]))
        #expect(affected(value, protected: ["work/plan.md.n62lock"]))
        #expect(!affected(value, protected: ["Other.md.n62lock"]))
        #expect(!affected(value, protected: []))
    }

    /// The text entered while the note was not protected, so a note that is protected now is affected, whatever was
    /// protected when the conversation began (it may have been protected, unprotected, read and protected again).
    @Test func aNoteOfTheListThatWasProtectedAtTheStartStillAffectsIt() {
        let value = evidence(["Garden.md"])
        #expect(affected(value, protected: ["Garden.md.n62lock"], started: ["Garden.md.n62lock"]))
    }

    @Test func aProtectedFolderAffectsTheNotesBelowIt() {
        let value = evidence(["Work/Deep/Plan.md"])
        #expect(affected(value, protected: ["folder:Work"]))
        #expect(affected(value, protected: ["folder:Work/Deep"]))
        #expect(!affected(value, protected: ["folder:Wor"]))
        #expect(!affected(value, protected: ["folder:Home"]))
    }

    @Test func anOpenEndedListAffectsAnyNewlyProtectedNote() {
        let value = evidence([], openEnded: true)
        #expect(affected(value, protected: ["Anything.md.n62lock"]))
        // What was protected when it began could not be read by the agent.
        #expect(!affected(value, protected: ["Anything.md.n62lock"], started: ["Anything.md.n62lock"]))
        #expect(
            affected(value, protected: ["Anything.md.n62lock", "New.md.n62lock"], started: ["Anything.md.n62lock"]))
        #expect(!affected(value, protected: []))
        // A conversation whose start is not known counts everything as new.
        #expect(value.isAffected(protected: ["Anything.md.n62lock"], started: nil, exists: everythingExists))
    }

    @Test func aNoteThatIsNotThereAnymoreFailsClosed() {
        let value = evidence(["Garden.md"])
        #expect(affected(value, protected: ["Other.md.n62lock"], exists: { _ in false }))
        #expect(
            !affected(value, protected: ["Other.md.n62lock"], started: ["Other.md.n62lock"], exists: { _ in false }))
        // A note that is only protected now is found under its locked name.
        #expect(!affected(value, protected: ["Other.md.n62lock"], exists: { $0 == "Garden.md.n62lock" }))
    }

    @Test func pathsAreStoredWithoutTheLockedSuffixAndOnce() {
        let value = evidence(["Garden.md.n62lock", "Garden.md"])
        #expect(value.paths == ["Garden.md"])
    }

    @Test func movesAreFollowed() {
        var value = evidence(["Work/Plan.md", "Garden.md"])
        value.follow([(from: "Work", to: "Archive/Work"), (from: "Garden.md", to: "Yard.md")])
        #expect(value.paths == ["Archive/Work/Plan.md", "Yard.md"])
    }

    @Test func theDigestIgnoresCaseAndTheSuffixAndDoesNotNameTheNote() {
        #expect(ProtectionDigest.of("Work/Plan.md.n62lock") == ProtectionDigest.of("work/PLAN.md.n62lock"))
        #expect(ProtectionDigest.of("Plan.md.n62lock") != ProtectionDigest.of("folder:Plan.md"))
        #expect(!ProtectionDigest.of("Plan.md.n62lock").contains("Plan"))
    }
}
