import Foundation
import SwiftUI
import TasksKit
import Testing

@testable import SharedUI

/// The text of a task in a row of the phone (#1720): what is shown and spoken, and where a tap opens a link.
@MainActor
@Suite struct TaskLinkTextTests {
    private final class Box<Value> {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    // MARK: The text

    @Test(arguments: [
        ("Pay the electricity bill – [mail](https://mail.example.com/u/0/inbox/42)", "Pay the electricity bill – mail"),
        ("Water the plants in [[Garden plan]]", "Water the plants in Garden plan"),
        ("Send the report – [[Garden plan|draft]]", "Send the report – draft"),
        ("Ask [[Nobody|the neighbour]] about the key", "Ask the neighbour about the key"),
        ("Compare [[Garden plan]] with [the shop](https://shop.example.com)", "Compare Garden plan with the shop"),
        ("Return the library books", "Return the library books"),
    ])
    func theTextIsSpokenWithLabels(written: String, spoken: String) {
        let parts = TaskTextParts.parts(of: written) { $0.target == "Garden plan" }
        #expect(parts.spokenText == spoken)
    }

    @Test func aLinkThatPointsNowhereIsNotOffered() {
        let parts = TaskTextParts.parts(of: "[[Nobody]], [[Garden plan|plan]] and [shop](https://shop.example.com)") {
            $0.target == "Garden plan"
        }
        #expect(parts.linkIndices.map { parts[$0].text } == ["plan", "shop"])
        #expect(TaskTextParts.parts(of: "Return the books") { _ in true }.linkIndices.isEmpty)
    }

    // MARK: The places of the links

    /// The letters of the links as the text draws them, `width` wide.
    private func letters(_ written: String, width: CGFloat) -> [TaskLinkArea] {
        let parts = TaskTextParts.parts(of: written) { _ in true }
        let found = Box<[TaskLinkArea]>([])
        let view = TaskLinkText(parts, linkColor: .blue)
            .font(.system(size: 17))
            .frame(width: width, alignment: .leading)
            .overlayPreferenceValue(Text.LayoutKey.self) { texts in
                GeometryReader { proxy in
                    Path { _ in found.value = TaskLinkArea.letters(in: texts, proxy) }
                }
            }
        _ = ImageRenderer(content: view).cgImage
        return found.value
    }

    @Test func aLinkIsFoundWhereItsLabelIsDrawn() throws {
        let found = letters("Pay the bill – [mail](https://mail.example.com)", width: 320)
        #expect(found.map(\.index) == [1])
        let mail = try #require(found.first).rect
        #expect(mail.minX > 80 && mail.maxX < 200, "after the text: \(mail)")
        #expect(mail.width > 20 && mail.width < 50, "only the label: \(mail)")
    }

    @Test func aLinkOnTwoLinesHasAPlaceOnBoth() {
        let found = letters("Read [the long report about the garden](https://example.com)", width: 180)
        #expect(Set(found.map(\.index)) == [1])
        #expect(Set(found.map(\.rect.minY)).count == found.count && found.count >= 2)
    }

    @Test func aTextWithoutLinksHasNoPlaces() {
        #expect(letters("Return the library books", width: 320).isEmpty)
    }

    @Test func aShortLabelIsEasyToHit() throws {
        let areas = TaskLinkArea.areas(around: [
            TaskLinkArea(index: 1, rect: CGRect(x: 100, y: 0, width: 20, height: 20))
        ])
        #expect(areas == [TaskLinkArea(index: 1, rect: CGRect(x: 92, y: -7, width: 36, height: 34))])
    }

    @Test func forThePointerOnlyTheLettersOpenTheLink() {
        let letters = [TaskLinkArea(index: 1, rect: CGRect(x: 100, y: 0, width: 20, height: 20))]
        #expect(TaskLinkArea.areas(around: letters, reach: .zero) == letters)
    }

    @Test func twoLinksNeverShareAPlace() throws {
        let areas = TaskLinkArea.areas(around: [
            TaskLinkArea(index: 0, rect: CGRect(x: 0, y: 0, width: 40, height: 20)),
            TaskLinkArea(index: 2, rect: CGRect(x: 44, y: 0, width: 40, height: 20)),
            TaskLinkArea(index: 4, rect: CGRect(x: 0, y: 22, width: 40, height: 20)),
        ])
        #expect(areas[0].rect.maxX == 42 && areas[1].rect.minX == 42)
        #expect(areas[0].rect.maxY == 21 && areas[2].rect.minY == 21)
        for first in areas.indices {
            for second in areas.indices where second > first {
                let shared = areas[first].rect.intersection(areas[second].rect)
                #expect(shared.isNull || shared.width * shared.height == 0)
            }
        }
    }

    // MARK: Opening and Tomorrow

    @Test func aLinkToANoteOpensItAndAFileDoesNotCountAsANote() async throws {
        let folder = try TempFolder()
        try folder.write("Home/Bills.md", "- [ ] pay [[Garden plan#Beds]] and [[receipt.pdf]]\n")
        try folder.write("Garden plan.md", "# Garden plan\n\ntext\n\n## Beds\n")
        try folder.write("receipt.pdf", "%PDF-1.4\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let files = Box<[String]>([])
        session.attachmentOpener = { files.value.append($0) }
        let model = TaskViewModel(session: session, kind: .noDate)
        await model.reload()
        let row = try #require(model.sections.flatMap(\.rows).first)
        let links = model.textParts(of: row).compactMap(\.link)
        try #require(links.count == 2)

        #expect(!model.openLinkFromList(links[1], of: row, besideList: false))
        #expect(files.value == ["receipt.pdf"] && session.openNotePath == nil)

        #expect(model.openLinkFromList(links[0], of: row, besideList: false))
        #expect(session.openNotePath == "Garden plan.md")
        // Back at the list of the phone the note is still open: the next tap opens it again.
        let count = session.noteOpenCount
        #expect(model.openLinkFromList(links[0], of: row, besideList: false))
        #expect(session.noteOpenCount == count + 1)
    }

    @Test func tomorrowIsOfferedForATaskStillToDo() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] call\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = TaskViewModel(session: session, kind: .noDate)
        await model.reload()
        var row = try #require(model.sections.flatMap(\.rows).first)
        let offers: [TaskState: Bool] = [
            .open: true, .inProgress: true, .done: false, .cancelled: false, .postponed: false,
        ]
        for state in TaskState.allCases {
            row.task = try #require(TaskItem.parse(line: "- [\(state.marker)] call"))
            #expect(row.task.state == state && row.offersTomorrow == offers[state], "\(state)")
        }
    }
}
