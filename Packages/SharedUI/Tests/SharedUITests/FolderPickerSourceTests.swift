import Foundation
import Testing

/// Settings › Folders and Roles on the iPhone and the iPad (docs/09).
@Suite struct FolderPickerSourceTests {
    /// The value of a picker draws the icon of a plain `Label` against the name.
    @Test func everyPickerOfFoldersKeepsTheIconApartFromTheName() throws {
        let page = ControlRulesSourceTests.repositoryRoot.appendingPathComponent("Apps/Note62-iOS/SettingsPages.swift")
        let text = try String(contentsOf: page, encoding: .utf8)
        let labels = text.components(separatedBy: "icon: session.folderIcon(").count - 1
        #expect(labels == 1, "use folderLabel, which puts a space between the icon and the name")
        #expect(text.contains(#"Label("\u{2002}" + path, icon: session.folderIcon(atPath: path))"#))
        #expect(text.components(separatedBy: "folderLabel(").count - 1 == 3, "the roles, the templates and folderLabel")
    }
}
