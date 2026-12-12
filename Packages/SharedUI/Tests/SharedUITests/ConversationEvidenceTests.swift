import Testing

@testable import SharedUI

/// Which newly protected notes touch a conversation (docs/16): everything that cannot be told is "affected".
@Suite struct ConversationEvidenceTests {
    private func evidence(_ paths: [String], openEnded: Bool = false) -> ConversationEvidence {
        var value = ConversationEvidence()
        value.add(contentsOf: paths)
        value.isOpenEnded = openEnded
        return value
    }

    private let everythingExists: (String) -> Bool = { _ in true }

    @Test func aProtectedNoteOfTheListAffectsTheConversation() {
        let value = evidence(["Garden.md", "Work/Plan.md"])
        #expect(value.isAffected(by: ["Garden.md.n62lock"], exists: everythingExists))
        #expect(value.isAffected(by: ["work/plan.md.n62lock"], exists: everythingExists))
        #expect(!value.isAffected(by: ["Other.md.n62lock"], exists: everythingExists))
        #expect(!value.isAffected(by: [], exists: everythingExists))
    }

    @Test func aProtectedFolderAffectsTheNotesBelowIt() {
        let value = evidence(["Work/Deep/Plan.md"])
        #expect(value.isAffected(by: ["folder:Work"], exists: everythingExists))
        #expect(value.isAffected(by: ["folder:Work/Deep"], exists: everythingExists))
        #expect(!value.isAffected(by: ["folder:Wor"], exists: everythingExists))
        #expect(!value.isAffected(by: ["folder:Home"], exists: everythingExists))
    }

    @Test func anOpenEndedListAffectsAnyProtectedNote() {
        let value = evidence([], openEnded: true)
        #expect(value.isAffected(by: ["Anything.md.n62lock"], exists: everythingExists))
        #expect(!value.isAffected(by: [], exists: everythingExists))
    }

    @Test func aNoteThatIsNotThereAnymoreFailsClosed() {
        let value = evidence(["Garden.md"])
        #expect(value.isAffected(by: ["Other.md.n62lock"], exists: { _ in false }))
        // A note that is only protected now is found under its locked name.
        #expect(!value.isAffected(by: ["Other.md.n62lock"], exists: { $0 == "Garden.md.n62lock" }))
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
}
