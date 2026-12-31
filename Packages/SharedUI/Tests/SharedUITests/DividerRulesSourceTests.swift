import Foundation
import Testing

/// Guards the one divider of the app (docs/09, #944) in the sources: every line is `ThinDivider` (one device pixel in the
/// theme's `divider` token), between the parts of the window through `WindowLine`. A raw `Divider()` or a line drawn as a 1 pt (or 0.5 pt)
/// frame fails the test. The places that must stay are listed in `exceptions` (file: count) with the reason.
@Suite("One thin divider in the sources")
struct DividerRulesSourceTests {
    /// A raw system divider (`SettingsBoxDivider()` and other names that end in `Divider` do not match).
    static let rawDivider = regex(#"(?<![A-Za-z0-9_])Divider\(\)"#)
    /// A line drawn by hand: a frame of 1 pt, 0.5 pt or `1 / scale` across. A clear spacer draws nothing.
    static let handDrawnLine = regex(
        #"(?<!Color\.clear)\.frame\(\s*(width|height):\s*(1|0?\.5|1\s*/\s*[A-Za-z0-9_.]+)\s*[,)]"#)

    static func regex(_ pattern: String) -> NSRegularExpression {
        do {
            return try NSRegularExpression(pattern: pattern)
        } catch {
            fatalError("Invalid pattern \(pattern): \(error)")
        }
    }

    /// The sources with UI of the Mac app, relative to the root of the repository.
    static let roots = [
        "Apps/Note62-macOS", "Packages/SharedUI/Sources", "Packages/EditorKit/Sources", "Packages/ViewsKit/Sources",
        "Packages/IconKit/Sources", "Packages/ThemeKit/Sources",
    ]

    /// Places that must stay as they are: the separators of menus (`Divider()` in a `Menu`, `.contextMenu` or
    /// `CommandMenu` is a menu separator drawn by the system, not a line).
    static let exceptions: [String: Int] = [
        "Apps/Note62-macOS/AgentACPModelPopover.swift": 1,
        "Apps/Note62-macOS/AgentModelPopover.swift": 1,
        "Apps/Note62-macOS/FavoritesSection.swift": 1,
        "Apps/Note62-macOS/NoteActions.swift": 1,
        "Apps/Note62-macOS/QuickTaskView.swift": 2,
        "Apps/Note62-macOS/RecentSection.swift": 1,
        "Apps/Note62-macOS/SidebarSections.swift": 3,
        "Apps/Note62-macOS/SidebarView.swift": 3,
        "Apps/Note62-macOS/TabBarView.swift": 1,
        "Apps/Note62-macOS/TaskRowView.swift": 3,
        "Apps/Note62-macOS/TaskViewPanel.swift": 3,
        "Apps/Note62-macOS/VaultActions.swift": 10,
        "Apps/Note62-macOS/VaultSettingsView.swift": 1,
        "Apps/Note62-macOS/ViewBarView.swift": 1,
    ]

    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    /// The number of raw dividers per file (only files that have some).
    static func occurrences(root: URL = repositoryRoot, roots: [String] = roots) throws -> [String: Int] {
        var result: [String: Int] = [:]
        for relative in roots {
            let base = root.appendingPathComponent(relative)
            guard let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else {
                continue
            }
            for case let url as URL in files where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                let count = count(in: text)
                if count > 0 {
                    result[String(url.path.dropFirst(root.path.count + 1))] = count
                }
            }
        }
        return result
    }

    static func count(in text: String) -> Int {
        let range = NSRange(text.startIndex..., in: text)
        return [rawDivider, handDrawnLine].reduce(0) { $0 + $1.numberOfMatches(in: text, range: range) }
    }

    @Test("Every divider in the sources is ThinDivider, apart from the listed menu separators")
    func noRawDividers() throws {
        let found = try Self.occurrences()
        for (file, count) in found.sorted(by: { $0.key < $1.key }) {
            let allowed = Self.exceptions[file] ?? 0
            #expect(count <= allowed, "\(file): \(count) raw dividers, allowed \(allowed) (use ThinDivider, docs/09)")
        }
    }

    @Test("A fixed place is removed from the exceptions")
    func exceptionsAreCurrent() throws {
        let found = try Self.occurrences()
        for (file, allowed) in Self.exceptions.sorted(by: { $0.key < $1.key }) {
            #expect((found[file] ?? 0) == allowed, "\(file): listed \(allowed), in the source \(found[file] ?? 0)")
        }
    }

    @Test("The counter finds raw dividers and hand drawn lines")
    func countsRawDividers() {
        #expect(Self.count(in: "VStack { header\n Divider()\n }") == 1)
        #expect(Self.count(in: "Rectangle().fill(chrome.border).frame(height: 1)") == 1)
        #expect(Self.count(in: "chrome.hairline.frame(width: 1, height: 12)") == 1)
        #expect(Self.count(in: "Rectangle().frame(height: 0.5)") == 1)
        #expect(Self.count(in: "Rectangle().frame(height: 1 / 3)") == 1)
        #expect(Self.count(in: "Rectangle().frame(width: 1 / displayScale)") == 1)
        #expect(Self.count(in: "Divider().frame(height: 12)") == 1)
        #expect(Self.count(in: "ThinDivider(.vertical, palette: chrome).frame(height: 12)") == 0)
        #expect(Self.count(in: "SettingsBoxDivider()") == 0)
        #expect(Self.count(in: "Color.clear.frame(height: 1).id(\"bottom\")") == 0)
        #expect(Self.count(in: "Rectangle().frame(height: 14)") == 0)
        #expect(Self.count(in: "Rectangle().frame(width: 10)") == 0)
    }
}
