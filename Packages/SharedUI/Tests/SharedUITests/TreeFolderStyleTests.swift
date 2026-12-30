import Testing

@testable import SharedUI

@Suite struct TreeFolderStyleTests {
    private func style(
        bold: Bool = true, dimmed: [String] = [], archive: String? = nil, dimsArchive: Bool = true
    ) -> TreeFolderStyle {
        var settings = AppearanceSettings()
        settings.boldFolders = bold
        settings.dimFolders = dimmed
        settings.dimsArchive = dimsArchive
        return TreeFolderStyle(settings: settings, archiveFolder: archive)
    }

    @Test func onlyFoldersAreBoldAndOnlyWithTheSetting() {
        #expect(style().isBold(isFolder: true))
        #expect(!style().isBold(isFolder: false))
        #expect(!style(bold: false).isBold(isFolder: true))
    }

    @Test func aDimmedFolderDimsWhatItHolds() {
        let style = style(dimmed: ["Areas/Old"])
        #expect(style.isDimmed("Areas/Old"))
        #expect(style.isDimmed("Areas/Old/A.md"))
        #expect(style.isDimmed("Areas/Old/Deep/B.md"))
        #expect(!style.isDimmed("Areas"))
        #expect(!style.isDimmed("Areas/Older"))
        #expect(!self.style().isDimmed("Areas/Old"))
    }

    @Test func theArchiveIsDimmedByItself() {
        let style = style(dimmed: ["Areas/Old"], archive: "Sklad")
        for path in ["Sklad", "Sklad/2025", "Sklad/2025/Trip.md", "Areas/Old/A.md"] {
            #expect(style.isDimmed(path), "\(path)")
        }
        for path in ["Archive", "Skladiště", "Areas", "Work/Sklad"] {
            #expect(!style.isDimmed(path), "\(path)")
        }
    }

    @Test func theSwitchTurnsOnlyTheArchiveOff() {
        let style = style(dimmed: ["Areas/Old"], archive: "Sklad", dimsArchive: false)
        #expect(!style.isDimmed("Sklad"))
        #expect(!style.isDimmed("Sklad/2025/Trip.md"))
        #expect(style.isDimmed("Areas/Old"))
        // Chosen by hand, it stays dimmed.
        #expect(self.style(dimmed: ["Sklad"], archive: "Sklad", dimsArchive: false).isDimmed("Sklad/A.md"))
    }
}
