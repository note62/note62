import Testing

@testable import SharedUI

@Suite struct NoteFindOfferTests {
    @Test func theEditorOffersReplacing() {
        #expect(NoteFindOffer.offer(shown: .editor, hasConflict: false, canReplace: true) == .searchAndReplace)
        #expect(NoteFindOffer.offer(shown: .split, hasConflict: false, canReplace: true) == .searchAndReplace)
    }

    @Test func thePreviewAndAReadOnlyEditorOnlySearch() {
        #expect(NoteFindOffer.offer(shown: .preview, hasConflict: false, canReplace: true) == .search)
        #expect(NoteFindOffer.offer(shown: .editor, hasConflict: false, canReplace: false) == .search)
    }

    @Test func aConflictOffersNothing() {
        #expect(NoteFindOffer.offer(shown: .editor, hasConflict: true, canReplace: true) == .nothing)
        #expect(NoteFindOffer.offer(shown: .preview, hasConflict: true, canReplace: false) == .nothing)
    }
}
