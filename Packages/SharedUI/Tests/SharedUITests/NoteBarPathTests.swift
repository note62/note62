import Testing

@testable import SharedUI

/// The room of the folder path in the bar of the note on the iPad (docs/09, "iPad").
struct NoteBarPathTests {
    /// Agent, the picker of three views and the menu.
    private let trailing: Double = 52 + 140 + 52

    private func width(
        bar: Double, path: Double, title: Double, trailing: Double? = nil, leading: Double = 52, scale: Double = 1
    ) -> Double? {
        NoteBarPath.width(
            NoteBarPath.Bar(
                width: bar, leading: leading, title: title, trailing: trailing ?? self.trailing, textScale: scale),
            path: path)
    }

    @Test func aWideBarShowsTheWholePath() {
        #expect(width(bar: 842, path: 120, title: 110) == 120)
        // Portrait, without the button of the column.
        #expect(width(bar: 772, path: 120, title: 110, leading: 0) == 120)
    }

    @Test func aLongPathTakesTheRoomThereIs() throws {
        let shown = try #require(width(bar: 842, path: 900, title: 110))
        #expect(shown >= NoteBarPath.minimumWidth)
        // Before the centered title.
        #expect(shown <= (842 - 110) / 2 - 52)
    }

    @Test func aLongTitleLeavesTheWholePathOut() {
        #expect(width(bar: 842, path: 120, title: 600) == nil)
        #expect(width(bar: 842, path: 300, title: 600) == nil)
    }

    @Test func aNarrowBarNeverShowsAFewLetters() {
        #expect(width(bar: 520, path: 300, title: 200) == nil)
        for bar in stride(from: 300.0, through: 1100, by: 10) {
            for title in [40.0, 110, 260, 500] {
                guard let shown = width(bar: bar, path: 700, title: title) else { continue }
                #expect(shown >= NoteBarPath.minimumWidth)
            }
        }
    }

    @Test func aShortPathIsShownAsAWholeInLittleRoom() {
        #expect(width(bar: 620, path: 40, title: 110) == 40)
    }

    @Test func theItemsAtTheRightPushTheTitleToThePath() {
        // Five wide items move the title from the middle toward the path.
        #expect(width(bar: 842, path: 900, title: 300, trailing: 420) == nil)
    }

    @Test func largeTextNeedsMoreRoomForAPartOfThePath() {
        #expect(width(bar: 772, path: 600, title: 110, leading: 0) != nil)
        #expect(width(bar: 772, path: 900, title: 360, leading: 0) != nil)
        #expect(width(bar: 772, path: 900, title: 360, leading: 0, scale: 1.5) == nil)
    }

    @Test func nothingIsShownBeforeTheBarIsMeasured() {
        #expect(width(bar: 0, path: 120, title: 110) == nil)
        #expect(width(bar: 842, path: 0, title: 110) == nil)
    }
}
