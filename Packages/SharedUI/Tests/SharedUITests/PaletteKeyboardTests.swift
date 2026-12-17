import Testing

@testable import SharedUI

@Suite struct PaletteKeyboardTests {
    @Test func escapeClosesThePanel() {
        #expect(PaletteKeyboard.action(for: .escape, hasAlternate: false) == .close)
        #expect(PaletteKeyboard.action(for: .escape, hasAlternate: true) == .close)
    }

    @Test func arrowsMoveTheSelection() {
        #expect(PaletteKeyboard.action(for: .up, hasAlternate: false) == .move(-1))
        #expect(PaletteKeyboard.action(for: .down, hasAlternate: false) == .move(1))
    }

    @Test func commandReturnNeedsAnAlternative() {
        #expect(PaletteKeyboard.action(for: .commandReturn, hasAlternate: true) == .submitAlternate)
        #expect(PaletteKeyboard.action(for: .commandReturn, hasAlternate: false) == nil)
    }

    @Test func escapeWaitsForAnInputMethod() {
        #expect(PaletteKeyboard.escapeClosesPanel(isComposingText: false))
        #expect(!PaletteKeyboard.escapeClosesPanel(isComposingText: true))
    }

    @Test func focusIsRetriedUntilTheFieldHasIt() {
        #expect(PaletteKeyboard.needsAnotherTry(fieldHasKeyboard: false, attempt: 0))
        #expect(!PaletteKeyboard.needsAnotherTry(fieldHasKeyboard: true, attempt: 0))
        let last = PaletteKeyboard.focusRetryDelays.count
        #expect(!PaletteKeyboard.needsAnotherTry(fieldHasKeyboard: false, attempt: last))
    }

    @Test func retryDelaysGrow() {
        let delays = PaletteKeyboard.focusRetryDelays
        #expect(delays == delays.sorted())
    }
}
