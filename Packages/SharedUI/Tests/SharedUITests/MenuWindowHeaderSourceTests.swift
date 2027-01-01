#if os(macOS)
import Foundation
import Testing

/// The header of the window under the menu bar icon (docs/09): Settings, then Open Note62 as the last icon (#1700).
/// The buttons stand in one row, so this is the order of the keyboard focus and of VoiceOver too.
@Suite struct MenuWindowHeaderSourceTests {
    @Test func openNote62IsTheLastIconAndSettingsKeepsItsShortcut() throws {
        let url = ControlRulesSourceTests.repositoryRoot
            .appendingPathComponent("Apps/Note62-macOS/MenuWindowView.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let start = try #require(source.range(of: "private struct MenuWindowHeader: View {"))
        let rest = source[start.upperBound...]
        let header = rest[..<(try #require(rest.range(of: "\n}\n"))).lowerBound]
        #expect(
            header.matches(of: /AppIconButton\(\.(\w+)/).map { String($0.1) }
                == ["sync", "newNote", "settings", "openWindow"])
        #expect(
            header.contains(
                /AppIconButton\(\.settings[^\n]*\n\s*\.keyboardShortcut\(",", modifiers: \.command\)/))
    }
}
#endif
