#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing

@testable import SharedUI

@MainActor private final class WidthLog {
    var widths: [String: CGFloat] = [:]
}

/// The row of a task laid out without a window (#1580): the due date and the other details are whole when the row has
/// room for them, whatever they are next to.
@MainActor
@Suite struct TaskRowLayoutTests {
    private static let text = "Call the plumber about the boiler and agree on a day when the whole family is at home"

    private func part(_ text: String, size: CGFloat = 11.5, _ log: WidthLog) -> some View {
        Text(verbatim: text).font(.system(size: size, weight: .medium)).lineLimit(1)
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { log.widths[text] = $0 })
    }

    private func natural(_ text: String) -> CGFloat {
        NSHostingView(rootView: Text(verbatim: text).font(.system(size: 11.5, weight: .medium)).fixedSize())
            .fittingSize.width
    }

    /// The widths of the parts of a row with the paddings and sizes of the app.
    private func widths(
        text: String, date: String, priority: String?, others: [String], row: CGFloat
    ) -> [String: CGFloat] {
        let log = WidthLog()
        let view = TaskRowLayout(spacing: 8) {
            Color.clear.frame(width: 18, height: 18)
            part(text, size: 13, log)
            TaskRowDetails {
                part(date, log).padding(.horizontal, 6)
            } others: {
                Text(verbatim: priority ?? "!!!").font(.system(size: 12.5, weight: .semibold)).fixedSize()
                    .opacity(priority == nil ? 0 : 1)
                ForEach(others, id: \.self) { part($0, log) }
            }
            Text(verbatim: "Work/Plan").font(.system(size: 11.5)).lineLimit(1)
            Text(verbatim: "Plan").font(.system(size: 11.5)).fixedSize().hidden()
        }
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: row, height: 26)
        for _ in 0..<2 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        return log.widths
    }

    /// Czech and English dates next to a tag of about the same width, which is where the equal shares cut them.
    @Test(arguments: [460.0, 660, 860], ["20. 12.", "Dec 20", "20. 12. 14:30", "Dec 20, 2:30 PM"])
    func theDetailsAreWholeWhenTheRowHasRoom(row: Double, date: String) throws {
        for priority in ["!!!", nil] {
            for others in [
                [], ["#work"], ["#projekt"], ["#domov"], ["#projekt", "#domov"], ["#projekt", "Every week"],
            ] {
                for text in ["Short", Self.text] {
                    let widths = widths(text: text, date: date, priority: priority, others: others, row: row)
                    for part in [date] + others {
                        let width = try #require(widths[part])
                        #expect(width >= natural(part), "\(part) of \(date) \(priority ?? "") \(others)")
                    }
                }
            }
        }
    }

    /// Not even the details fit: the tag is cut and the date stays.
    @Test func theDateIsTheLastDetailToBeCut() throws {
        let widths = widths(text: Self.text, date: "20. 12.", priority: "!!!", others: ["#projekt"], row: 190)
        #expect(try #require(widths["20. 12."]) >= natural("20. 12."))
        #expect(try #require(widths["#projekt"]) < natural("#projekt"))
    }
}
#endif
