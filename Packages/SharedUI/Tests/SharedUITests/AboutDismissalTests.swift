import Testing

@testable import SharedUI

@Suite("Zavření okna O aplikaci")
struct AboutDismissalTests {
    @Test("Esc okno zavře, jiné klávesy ne")
    func escapeCloses() {
        #expect(AboutDismissal.closes(onKeyCode: 53))
        #expect(!AboutDismissal.closes(onKeyCode: 13))
        #expect(!AboutDismissal.closes(onKeyCode: 36))
    }

    @Test("Ztráta klíčového stavu zavře viditelné okno, zavírané ne")
    func resignKeyCloses() {
        #expect(AboutDismissal.closesOnResignKey(isVisible: true))
        #expect(!AboutDismissal.closesOnResignKey(isVisible: false))
    }
}
