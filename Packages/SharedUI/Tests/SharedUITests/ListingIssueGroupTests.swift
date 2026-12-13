import Foundation
import SyncKit
import Testing

@testable import SharedUI

@MainActor
@Suite struct ListingIssueGroupTests {
    private func issue(_ kind: ListingIssue.Kind, _ name: String) -> ListingIssue {
        ListingIssue(kind: kind, name: name)
    }

    @Test func groupsComeInTheOrderOfSeverityWithSortedNamesWithoutRepeats() {
        let groups = ListingIssueGroup.groups(of: [
            issue(.foreignName, "x.txt"), issue(.nameNotNFC, "b"), issue(.nameNotNFC, "a"), issue(.nameNotNFC, "a"),
            issue(.unopenableName, "tok"),
        ])
        #expect(groups.map(\.kind) == [.unopenableName, .nameNotNFC, .foreignName])
        #expect(groups[1].names == ["a", "b"])
        #expect(groups[1].count == 2)
    }

    @Test func aLongGroupShowsFirstNamesAndCountsTheRest() throws {
        let issues = (0..<8).map { issue(.duplicateName, "n\($0).md") }
        let group = try #require(ListingIssueGroup.groups(of: issues).first)
        #expect(group.count == 8)
        #expect(group.names.count == ListingIssueGroup.shownNames)
        #expect(group.hiddenCount == 3)
    }

    @Test func onlyUnopenableNamesPauseDeletionsAndForeignOnesDoNotHurt() {
        let groups = ListingIssueGroup.groups(of: ListingIssue.Kind.allCasesForTests.map { issue($0, "n") })
        #expect(groups.filter(\.pausesDeletions).map(\.kind) == [.unopenableName])
        #expect(groups.filter { !$0.affectsSynchronization }.map(\.kind) == [.foreignName])
    }

    @Test func aCompleteListingReplacesWhatWasKnownAndAnIncrementalOneAddsToIt() {
        let old = [issue(.nameNotNFC, "a")]
        let new = [issue(.duplicateName, "b")]
        #expect(ListingIssueGroup.updated(old, with: new, complete: true) == new)
        #expect(ListingIssueGroup.updated(old, with: new, complete: false) == old + new)
        #expect(ListingIssueGroup.updated(old, with: old, complete: false) == old)
        // An incremental listing that saw nothing does not clear what a complete one found.
        #expect(ListingIssueGroup.updated(old, with: [], complete: false) == old)
        #expect(ListingIssueGroup.updated(old, with: [], complete: true).isEmpty)
    }
}

extension ListingIssue.Kind {
    fileprivate static var allCasesForTests: [Self] { [.nameNotNFC, .duplicateName, .foreignName, .unopenableName] }
}
