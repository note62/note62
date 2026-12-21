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

    @Test func aNameThatCollidesKeepsTheFileItCollidesWith() throws {
        let groups = ListingIssueGroup.groups(of: [
            ListingIssue(kind: .nameNotNFC, name: "cafe\u{301}.md", collidesWith: "caf\u{E9}.md"),
            issue(.nameNotNFC, "plain\u{301}.md"),
        ])
        let group = try #require(groups.first)
        #expect(group.collisions == ["cafe\u{301}.md": "caf\u{E9}.md"])
        #expect(group.names.count == 2)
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
        let pausing: [ListingIssue.Kind] = groups.filter(\.pausesDeletions).map(\.kind)
        let harmless: [ListingIssue.Kind] = groups.filter { !$0.affectsSynchronization }.map(\.kind)
        #expect(pausing == [.unopenableName])
        #expect(harmless == [.foreignName])
    }
}

extension ListingIssue.Kind {
    fileprivate static var allCasesForTests: [Self] { [.nameNotNFC, .duplicateName, .foreignName, .unopenableName] }
}
