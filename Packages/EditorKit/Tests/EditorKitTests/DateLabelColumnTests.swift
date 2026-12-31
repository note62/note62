#if canImport(AppKit)
import AppKit
import Testing

@testable import EditorKit

/// The labels of the date picker are whole in every language (#1566).
@Suite struct DateLabelColumnTests {
    private func labels(_ language: String) throws -> [String] {
        let path = try #require(Bundle.module.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        return DateLabelColumn.labels(bundle: bundle, language: language)
    }

    private func widest(_ labels: [String]) -> CGFloat {
        labels.map { ($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width }.max() ?? 0
    }

    @Test func theEnglishPickerIsAsItWas() throws {
        #expect(DateLabelColumn.width(of: try labels("en")) == 52)
    }

    @Test func theCzechLabelsAreWhole() throws {
        let czech = try labels("cs")
        #expect(Set(["Každý", "Každé", "Každých"]).isSubset(of: czech))
        #expect(DateLabelColumn.width(of: czech) >= widest(czech))
    }

    /// The English texts longer by 40 %, as `LongLanguage` in the tests of SharedUI makes them.
    @Test func longLabelsAreWhole() throws {
        let long = try labels("en").map { $0 + "aneriogeistlumo".prefix(max(3, ($0.count * 2 + 4) / 5)) }
        #expect(DateLabelColumn.width(of: long) >= widest(long))
    }
}
#endif
