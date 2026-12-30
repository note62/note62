#if canImport(AppKit)
import AppKit
import Testing

@testable import ThemeKit

/// The column of the labels of a form (#1566).
@Suite struct LabelColumnTests {
    private func width(_ labels: [String]) -> CGFloat {
        LabelColumn.width(of: labels, size: 12, least: 52, most: 84)
    }

    @Test func shortLabelsKeepTheWidthOfTheForm() {
        #expect(width([]) == 52)
        #expect(width(["Time", "Repeat"]) == 52)
    }

    @Test func aLongerLabelMakesTheColumnWiderAndFits() {
        let label = "Opakování"
        let needed = (label as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width
        #expect(needed > 52)
        #expect(width(["Čas", label]) >= needed)
        #expect(width(["Čas", label]) <= needed + 2)
    }

    @Test func theControlsKeepTheirRoom() {
        #expect(width([String(repeating: "Wiederholen", count: 5)]) == 84)
    }
}
#endif
