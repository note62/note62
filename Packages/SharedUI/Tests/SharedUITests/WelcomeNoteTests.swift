import Testing
import VaultKit

@testable import SharedUI

/// The file name of the welcome note is a name in the vault: Czech in Czech, English in every other language (#1618).
@Suite struct WelcomeNoteTests {
    @Test(arguments: [
        (TextLanguage.czech, "Vítej v Note62.md"), (.english, "Welcome to Note62.md"),
        (.german, "Welcome to Note62.md"), (.spanish, "Welcome to Note62.md"), (.french, "Welcome to Note62.md"),
    ])
    func theFileNameFollowsTheRuleOfNamesInAVault(language: TextLanguage, name: String) {
        #expect(WelcomeNote.localized(in: language).fileName == name)
    }
}
