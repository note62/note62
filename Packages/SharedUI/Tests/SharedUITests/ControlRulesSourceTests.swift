import Foundation
import Testing

/// Guards the rules of the controls (docs/09, "Ovládací prvky", #849) in the sources: no system button style, no
/// system picker style and no `onTapGesture` instead of a button. Places that still break a rule are listed in
/// `exceptions` (file: count). A new one fails the test; a fixed one has to be removed from the list (or its count
/// lowered), so the list only shrinks.
@Suite("Pravidla ovládacích prvků ve zdrojích")
struct ControlRulesSourceTests {
    /// What the rules forbid.
    static let forbidden = [
        ".buttonStyle(.bordered)", ".buttonStyle(.borderedProminent)", ".buttonStyle(.link)",
        ".buttonStyle(.borderless)", ".pickerStyle(.segmented)", ".pickerStyle(.menu)", ".pickerStyle(.inline)",
        ".pickerStyle(.radioGroup)", ".onTapGesture",
    ]

    /// The sources with UI, relative to the root of the repository.
    static let roots = [
        "Apps/Note62-macOS", "Packages/SharedUI/Sources", "Packages/EditorKit/Sources", "Packages/ViewsKit/Sources",
        "Packages/IconKit/Sources", "Packages/ThemeKit/Sources",
    ]

    /// Known deviations, fixed by area in #849 (part 2). Shrink it with every fix, never grow it.
    static let exceptions: [String: Int] = [
        "Apps/Note62-macOS/AgentACPModelPopover.swift": 1,
        "Apps/Note62-macOS/AgentModelPopover.swift": 2,
        "Apps/Note62-macOS/AttachmentView.swift": 1,
        "Apps/Note62-macOS/FavoritesSection.swift": 1,
        "Apps/Note62-macOS/LockViews.swift": 1,
        "Apps/Note62-macOS/McpSettingsView.swift": 1,
        "Apps/Note62-macOS/NoteHistoryView.swift": 1,
        "Apps/Note62-macOS/PalettePanel.swift": 2,
        "Apps/Note62-macOS/PanelDivider.swift": 1,
        "Apps/Note62-macOS/SavedViewsSection.swift": 1,
        "Apps/Note62-macOS/SidebarSections.swift": 1,
        "Apps/Note62-macOS/SidebarView.swift": 4,
        "Apps/Note62-macOS/TabBarView.swift": 1,
        "Apps/Note62-macOS/TaskRowView.swift": 1,
        "Apps/Note62-macOS/TaskViewPanel.swift": 1,
        "Apps/Note62-macOS/VaultSettingsView.swift": 2,
        "Apps/Note62-macOS/ViewCalendarView.swift": 2,
        "Apps/Note62-macOS/ViewKanbanView.swift": 1,
        "Apps/Note62-macOS/ViewPanel.swift": 1,
        "Apps/Note62-macOS/WelcomeView.swift": 2,
        "Packages/EditorKit/Sources/EditorKit/Platform/CompletionPopup+macOS.swift": 1,
        "Packages/EditorKit/Sources/EditorKit/Platform/DatePopup+macOS.swift": 1,
    ]

    static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    /// The number of forbidden spots per file (only files that have some).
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
        forbidden.reduce(0) { $0 + text.components(separatedBy: $1).count - 1 }
    }

    @Test("Ve zdrojích přibývají jen výjimky z pravidel, které už jsou v seznamu")
    func noNewDeviations() throws {
        let found = try Self.occurrences()
        for (file, count) in found.sorted(by: { $0.key < $1.key }) {
            let allowed = Self.exceptions[file] ?? 0
            #expect(count <= allowed, "\(file): \(count) odchylek, povoleno \(allowed) (viz docs/09, Ovládací prvky)")
        }
    }

    @Test("Opravené místo se ze seznamu výjimek odebere")
    func exceptionsAreCurrent() throws {
        let found = try Self.occurrences()
        for (file, allowed) in Self.exceptions.sorted(by: { $0.key < $1.key }) {
            #expect((found[file] ?? 0) == allowed, "\(file): v seznamu \(allowed), ve zdroji \(found[file] ?? 0)")
        }
    }

    @Test("Počítadlo pozná zakázané styly a prvky")
    func countsForbidden() {
        #expect(Self.count(in: "Button(\"A\") {}.buttonStyle(.bordered)") == 1)
        #expect(Self.count(in: "Text(\"A\").onTapGesture { }") == 1)
        #expect(Self.count(in: "Picker(\"A\", selection: $x) {}.pickerStyle(.segmented)") == 1)
        #expect(Self.count(in: "Button(\"A\") {}.buttonStyle(.plain)") == 0)
        #expect(Self.count(in: "AppIconButton(.save, label: \"Save\") {}") == 0)
    }
}
