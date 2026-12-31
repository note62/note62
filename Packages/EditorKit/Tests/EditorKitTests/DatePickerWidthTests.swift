#if canImport(AppKit)
import AppKit
import SwiftUI
import TasksKit
import Testing

@testable import EditorKit

/// The rows of the date picker are whole in every language, also in those that wait in `l10n/` (#1624).
@Suite struct DatePickerWidthTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    private func bundled(_ language: String) throws -> CGFloat {
        let path = try #require(Bundle.module.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        let labels = DateLabelColumn.labels(bundle: bundle, language: language)
        return DatePickerWidth.width(labelColumn: DateLabelColumn.width(of: labels)) {
            bundle.localizedString(forKey: $0, value: nil, table: nil)
        }
    }

    @Test func theEnglishPickerIsAsWideAsItsCalendar() throws {
        #expect(try bundled("en") == 248)
    }

    /// "Odebrat datum", "Zrušit" and "Nastavit" need a little more.
    @Test func theCzechPickerGrowsOnlyByWhatItsButtonsNeed() throws {
        let width = try bundled("cs")
        #expect(width > 248 && width < 280)
    }

    /// The calculation is checked against the row SwiftUI lays out, with the button that removes the date.
    @Test(arguments: ["en", "cs"]) @MainActor
    func theButtonsAreWhole(language: String) throws {
        let today = try #require(TaskDate(year: 2026, month: 12, day: 31))
        let model = DatePopupModel(
            value: DatePickerValue(date: today), allowsRecurrence: true, today: today, mode: .edit(canRemove: true))
        let tokens = EditorStyle(theme: .paper, appearance: .light).tokens
        let panel = DatePickerPanel(model: model, palette: DatePanelPalette(tokens: tokens))
        let row = panel.footer.fixedSize().environment(\.locale, Locale(identifier: language))
        let needed = NSHostingView(rootView: row).fittingSize.width + 2 * DatePickerWidth.margin
        #expect(needed <= (try bundled(language)))
    }

    @Test(arguments: ["de", "es", "fr"])
    func aPreparedLanguageFitsWithoutReachingTheLimit(language: String) throws {
        let url = Self.root.appendingPathComponent("l10n/\(language)/tasks.json")
        let texts = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let every = try #require(texts["recurrence.custom.every"] as? [String: String])
        let labels = DateLabelColumn.keys.compactMap { texts[$0] as? String } + every.values
        #expect(labels.count == DateLabelColumn.keys.count + every.count)
        var missing: [String] = []
        let width = DatePickerWidth.width(labelColumn: DateLabelColumn.width(of: labels)) { key in
            guard let text = texts[key] as? String else {
                missing.append(key)
                return ""
            }
            return text
        }
        #expect(missing.isEmpty)
        #expect(width > 248 && width < DatePickerWidth.most)
    }
}
#endif
