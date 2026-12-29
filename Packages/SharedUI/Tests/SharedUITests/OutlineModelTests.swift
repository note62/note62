import Foundation
import Observation
import Testing

@testable import SharedUI

@MainActor
@Suite struct OutlineModelTests {
    @Test func listsTheHeadingsWithLevelsAndLines() {
        let items = OutlineModel.items(in: "# One\n\ntext\n\n## Two\n\n### Three\n")
        #expect(items.map(\.title) == ["One", "Two", "Three"])
        #expect(items.map(\.level) == [1, 2, 3])
        #expect(items.map(\.line) == [0, 4, 6])
    }

    @Test func ignoresCodeFrontmatterAndEmptyHeadings() {
        let text = """
            ---
            title: x
            ---
            # Real

            ```
            # not a heading
            ```

            #
            ## Second
            """
        #expect(OutlineModel.items(in: text).map(\.title) == ["Real", "Second"])
    }

    @Test func theRecordOfAHabitIsCalledLog() {
        let body = "## !record\n\n## !record of May\n"
        #expect(OutlineModel.items(in: "---\nhabit: 3\n---\n" + body).map(\.title) == ["Log", "!record of May"])
        #expect(OutlineModel.items(in: body).map(\.title) == ["!record", "!record of May"])
    }

    @Test func showsTheTextWithoutMarkup() {
        let items = OutlineModel.items(
            in: "# **Bold** and `code`\n## See [[Other|the other]] and [link](https://x.y)\n")
        #expect(items.map(\.title) == ["Bold and code", "See the other and link"])
    }

    @Test func theCurrentSectionFollowsTheLine() {
        let model = OutlineModel()
        model.update(text: "intro\n\n# One\n\ntext\n\n## Two\n\nmore\n")
        model.currentLine = 0
        #expect(model.current == nil)
        model.currentLine = 2
        #expect(model.current?.title == "One")
        model.currentLine = 5
        #expect(model.current?.title == "One")
        model.currentLine = 6
        #expect(model.current?.title == "Two")
        model.currentLine = 99
        #expect(model.current?.title == "Two")
    }

    @Test func updatingFollowsTheText() {
        let model = OutlineModel()
        model.update(text: "## A\n")
        #expect(model.baseLevel == 2)
        model.update(text: "## A\n# B\n")
        #expect(model.items.count == 2)
        #expect(model.baseLevel == 1)
        model.update(text: "plain\n")
        #expect(model.items.isEmpty)
    }

    @Test func theLastMoveWinsBetweenTheCaretAndTheScroll() {
        let model = OutlineModel()
        model.update(text: "# One\n\ntext\n\n## Two\n\nmore\n\n## Three\n")
        model.follow(caretLine: 0)
        #expect(model.current?.title == "One")
        // Scrolling the editor moves the section to the first visible line, whatever the caret says.
        model.follow(topLine: 4.6)
        #expect(model.current?.title == "Two")
        model.follow(topLine: 8.0)
        #expect(model.current?.title == "Three")
        model.follow(topLine: 2.9)
        #expect(model.current?.title == "One")
        // A move of the caret takes over again.
        model.follow(caretLine: 6)
        #expect(model.current?.title == "Two")
        model.follow(previewLine: 8)
        #expect(model.current?.title == "Three")
    }

    @Test func aBadScrollOrCaretLineIsHarmless() {
        let model = OutlineModel()
        model.update(text: "# One\n\n## Two\n")
        model.follow(topLine: 2)
        model.follow(topLine: .nan)
        #expect(model.current?.title == "Two")
        model.follow(topLine: -3)
        #expect(model.current?.title == "One")
        model.follow(caretLine: -1)
        #expect(model.current?.title == "One")
    }

    private final class Counter: @unchecked Sendable {
        private(set) var value = 0
        func increment() { value += 1 }
    }

    @MainActor private final class Clock {
        var date = Date(timeIntervalSince1970: 1000)
    }

    @Test func theScrollThatShowsAClickedHeadingDoesNotChooseAnother() {
        let clock = Clock()
        let model = OutlineModel(now: { clock.date })
        model.update(text: "# One\n\ntext\n\n## Two\n\nmore\n\n## Three\n")
        model.jump(to: 8)
        #expect(model.current?.title == "Three")
        // The editor reports that it scrolled to show the heading at its bottom edge: ignored.
        model.follow(topLine: 2)
        #expect(model.current?.title == "Three")
        // Later the wheel decides again.
        clock.date = clock.date.addingTimeInterval(OutlineModel.scrollQuietPeriod + 0.01)
        model.follow(topLine: 2)
        #expect(model.current?.title == "One")
    }

    @Test func aScrollRightAfterAMoveOfTheCaretNotYetReadIsTheCaretsDoing() {
        let model = OutlineModel()
        model.update(text: "# One\n\ntext\n\n## Two\n\nmore\n")
        model.follow(caretLine: 6, location: 40)
        #expect(model.current?.title == "Two")
        // The caret is at 41 now (not read yet): the editor scrolled because of it.
        model.follow(topLine: 0, caretLocation: 41)
        #expect(model.current?.title == "Two")
        // The caret did not move: the wheel.
        model.follow(topLine: 0, caretLocation: 40)
        #expect(model.current?.title == "One")
    }

    @Test func theCurrentSectionIsStoredOnlyWhenItChanges() {
        let model = OutlineModel()
        model.update(text: "# One\n\ntext\n\n## Two\n")
        let changes = Counter()
        withObservationTracking({ _ = model.current }, onChange: { changes.increment() })
        model.follow(topLine: 1)
        model.follow(topLine: 2)
        #expect(changes.value == 0)
        model.follow(topLine: 4)
        #expect(changes.value == 1)
    }
}
