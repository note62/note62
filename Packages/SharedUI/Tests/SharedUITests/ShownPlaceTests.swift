import Testing
import VaultKit

@testable import SharedUI

/// What a layer over the middle column (the detail of a habit on the iPad) closes on.
@MainActor
@Suite struct ShownPlaceTests {
    @Test(arguments: [true, false])
    func everyAskedForPlaceIsCounted(showsTabs: Bool) async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        session.abilities.showsTabs = showsTabs

        var seen = session.placeShownCount
        func counted() -> Bool {
            defer { seen = session.placeShownCount }
            return session.placeShownCount > seen
        }
        session.open("A.md")
        #expect(counted(), "a note")
        session.open("A.md")
        #expect(counted(), "the note that is open already")
        session.openFixedView(.taskBoard)
        #expect(counted(), "a view over the note")
        session.openFixedView(.calendar)
        #expect(counted(), "a view over another view")
        session.openFixedView(.calendar)
        #expect(counted(), "the view that is shown already")
    }
}
