import Testing

@testable import SharedUI

@Suite struct TreeFolderStyleTests {
    private func style(bold: Bool = true, dimmed: [String] = []) -> TreeFolderStyle {
        var settings = AppearanceSettings()
        settings.boldFolders = bold
        settings.dimFolders = dimmed
        return TreeFolderStyle(settings: settings)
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
}
