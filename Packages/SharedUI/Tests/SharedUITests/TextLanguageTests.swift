import AgentKit
import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

/// A language of the app is a case of `TextLanguage` (#1565). What the compiler cannot ask for is checked here.
@Suite struct TextLanguageTests {
    @Test func englishIsTheFallback() {
        #expect(TextLanguage(code: "cs-CZ") == .czech)
        #expect(TextLanguage(code: "cs_CZ") == .czech)
        for code in ["en", "en-GB", "it", "ja-JP", "csb", "", nil] {
            #expect(TextLanguage(code: code) == .english, "\(code ?? "nil")")
        }
        #expect(TextLanguage.allCases.first == .english)
    }

    /// The order and the names of the language menu.
    @Test func languagesAreNamedInTheirOwnLanguage() {
        #expect(TextLanguage.allCases.map(\.nativeName) == ["English", "Čeština", "Deutsch", "Español", "Français"])
    }

    /// The app has every language with texts in the code, and typed dates are read in it.
    @Test(arguments: ["de", "es", "fr"]) func aLanguageIsSwitchedOn(code: String) throws {
        let language = try #require(TextLanguage(rawValue: code))
        #expect(TextLanguage.allCases.contains(language))
        #expect(TextLanguage(code: code + "-CH") == language)
        #expect(NaturalDue.table(for: Locale(identifier: code)).language == code)
    }

    /// Names in a vault are Czech in Czech and English in every other language.
    @Test(arguments: [TextLanguage.german, .spanish, .french]) func namesInAVaultAreEnglish(language: TextLanguage) {
        #expect(ParaFolderNames(language: language) == .english)
        #expect(CaptureDesk.defaultNoteName(in: language) == "Scratchpad.md")
    }

    @Test(arguments: TextLanguage.allCases) func typedDatesHaveATableOfEveryLanguage(language: TextLanguage) {
        #expect(NaturalDue.table(for: Locale(identifier: language.rawValue)).language == language.rawValue)
    }

    @Test func theFoldersOfTheTemplateKeepTheirNames() {
        #expect(
            ParaFolderNames(language: .czech)
                == ParaFolderNames(
                    inbox: "Inbox", projects: "Projekty", areas: "Oblasti", resources: "Zdroje", archive: "Archiv",
                    journal: "Denní poznámky"))
        #expect(
            ParaFolderNames(language: .english)
                == ParaFolderNames(
                    inbox: "Inbox", projects: "Projects", areas: "Areas", resources: "Resources", archive: "Archive"))
    }

    /// A vault made in one language and used in another: its folders, its quick note and the language of `AGENTS.md`
    /// stay as they were written.
    @Test func whatIsWrittenInAVaultStaysWhenTheLanguageChanges() throws {
        let folder = try TempFolder()
        let vault = try Vault.open(at: folder.url)
        let roles = try vault.applyParaTemplate(names: ParaFolderNames(language: .czech))
        try vault.setQuickNote("Inbox/" + CaptureDesk.defaultNoteName(in: .czech))
        _ = try vault.writeAgentInstructions(AgentWizardAnswers(), languageCode: "cs", allowAppend: false)

        #expect(try vault.adoptQuickNote("Inbox/" + CaptureDesk.defaultNoteName(in: .english)) == "Inbox/Zápisník.md")
        #expect(roles[.projects] == "Projekty")
        #expect(vault.folder(for: .projects) == "Projekty")
        #expect(AgentVaultStructure.status(in: vault) == .current)
        try vault.setFolderRole(.areas, to: nil)
        #expect(try AgentVaultStructure.refresh(in: vault))
        let text = try vault.readNote(at: "AGENTS.md")
        #expect(text.contains("## Struktura vaultu (Note62)"))
        #expect(!text.contains("## Vault structure"))
    }
}
