import Foundation
import Testing

/// The bars of the iPhone and the iPad (docs/09, "Lišty"): flat and without the glass plates of the system. A new
/// screen or button cannot bring them back.
@Suite struct BarRulesSourceTests {
    /// The iOS sources with a bar, by their path from the root.
    private static func sources() throws -> [String: String] {
        let root = ControlRulesSourceTests.repositoryRoot
        var result: [String: String] = [:]
        for folder in ["Apps/Note62-iOS", "Packages/EditorKit/Sources/EditorKit/Platform"] {
            let base = root.appendingPathComponent(folder)
            let files = try #require(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let url as URL in files where url.pathExtension == "swift" {
                guard folder.hasPrefix("Apps") || url.lastPathComponent.hasSuffix("+iOS.swift") else { continue }
                result[url.lastPathComponent] = try String(contentsOf: url, encoding: .utf8)
            }
        }
        return result
    }

    private static func count(_ pattern: String, in text: String) -> Int {
        text.matches(of: try! Regex(pattern)).count  // swiftlint:disable:this force_try
    }

    @Test func everyToolbarItemHasNoPlate() throws {
        for (name, text) in try Self.sources() where name != "FlatBars.swift" {
            let items = Self.count(#"\bToolbarItem(Group)?\("#, in: text)
            let flat = Self.count(#"\.sharedBackgroundVisibility\(\.hidden\)"#, in: text)
            #expect(items == flat, "\(name): use FlatToolbarItem, or hide the plate of the item (docs/09)")
        }
    }

    @Test func everyTitledScreenHasTheFlatBar() throws {
        for (name, text) in try Self.sources() where name.hasSuffix("+iOS.swift") == false {
            let titles = Self.count(#"\.navigationTitle\("#, in: text)
            let bars = Self.count(#"\.flatBar\(\)"#, in: text)
            #expect(bars >= titles, "\(name): a screen with a bar takes .flatBar() (docs/09)")
        }
    }

    /// Selecting notes replaces the whole screen, so the bar is set outside of it.
    @Test func theSelectionOfNotesKeepsTheFlatBar() throws {
        for (name, text) in try Self.sources() {
            guard let selecting = text.range(of: ".noteSelecting(session)") else { continue }
            #expect(text[selecting.upperBound...].contains(".flatBar()"), "\\(name): .flatBar() after .noteSelecting")
        }
    }

    /// A pushed screen takes the back button without the plate, and with it the swipe back.
    @Test func everyPushedScreenHasTheFlatBackButton() throws {
        for (name, text) in try Self.sources() where name != "FlatBars.swift" {
            let pushes = Self.count(#"\.navigationDestination\(|\bNavigationLink(\("[^"]*"\))? \{"#, in: text)
            let flat = Self.count(#"\.flatBack\(\)"#, in: text)
            #expect(flat >= pushes, "\\(name): the destination of a push takes .flatBack() (docs/09)")
        }
    }

    /// The field of `.searchable` is a glass plate that cannot be changed; screens take `FlatSearchField`.
    @Test func noScreenHasTheSearchFieldOfTheSystem() throws {
        for (name, text) in try Self.sources() {
            #expect(Self.count(#"\.searchable\("#, in: text) == 0, "\(name): use FlatSearchField (docs/09)")
        }
    }

    /// A sheet of less than the full height is glass unless it paints its background.
    @Test func everyPartialSheetIsOpaque() throws {
        for (name, text) in try Self.sources() where name != "FlatBars.swift" {
            let partial = Self.count(#"\.presentationDetents\("#, in: text)
            let flat = Self.count(#"\.flatSheet\(\)"#, in: text)
            #expect(flat >= partial, "\(name): a sheet of part of the height takes .flatSheet() (docs/09)")
        }
    }

    /// A form without a background of its own stands on the grouped one of the system, not on that of the theme.
    @Test func everyFormIsOnTheThemeBackground() throws {
        // The sheets of EditorKit have no theme of the app.
        for (name, text) in try Self.sources() where name != "FlatBars.swift" && !name.hasSuffix("+iOS.swift") {
            guard Self.count(#"\bForm \{"#, in: text) > 0 else { continue }
            let themed = Self.count(#"\.flatForm\(\)|\.settingsPage\(|\.scrollContentBackground\(\.hidden\)"#, in: text)
            #expect(themed > 0, "\(name): a form takes .flatForm() (docs/09)")
        }
    }
}
