#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing

@testable import SharedUI

@MainActor private final class FrameLog {
    var frames: [String: CGRect] = [:]
}

/// The row of a task laid out without a window (#1580): the due date and the other details are whole when the row has
/// room for them, whatever they are next to.
@MainActor
@Suite struct TaskRowLayoutTests {
    private nonisolated static let text =
        "Call the plumber about the boiler and agree on a day when the whole family is at home"

    private func part(_ text: String, size: CGFloat = 11.5, _ log: FrameLog) -> some View {
        Text(verbatim: text).font(.system(size: size, weight: .medium)).lineLimit(1)
            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }, action: { log.frames[text] = $0 })
    }

    private func natural(_ text: String) -> CGFloat {
        NSHostingView(rootView: Text(verbatim: text).font(.system(size: 11.5, weight: .medium)).fixedSize())
            .fittingSize.width
    }

    /// The widths of the parts of a row with the paddings and sizes of the app.
    private func widths(
        text: String, date: String, priority: String?, others: [String], row: CGFloat
    ) -> [String: CGFloat] {
        frames(text: text, date: date, priority: priority, others: others, row: row).mapValues(\.width)
    }

    private func frames(
        text: String, date: String, priority: String?, others: [String], note: String = "Plan", row: CGFloat
    ) -> [String: CGRect] {
        let log = FrameLog()
        let view = TaskRowLayout(spacing: 8, minHeight: 26) {
            Color.clear.frame(width: 18, height: 18)
            part(text, size: 13, log)
            part(date, log).padding(.horizontal, 6).layoutPriority(1)
            Text(verbatim: priority ?? "!!!").font(.system(size: 12.5, weight: .semibold)).fixedSize()
                .opacity(priority == nil ? 0 : 1).frame(minWidth: 0).clipped()
                .onGeometryChange(
                    for: CGRect.self, of: { $0.frame(in: .global) }, action: { log.frames["priority"] = $0 }
                )
                .layoutPriority(priority == nil ? 0 : 1)
            ForEach(others, id: \.self) { part($0, log) }
            Text(verbatim: "Work/" + note).font(.system(size: 11.5)).lineLimit(1)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }, action: { log.frames["note"] = $0 })
            Text(verbatim: note).font(.system(size: 11.5)).fixedSize().hidden()
        }
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: row, height: 100)
        for _ in 0..<2 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.002))
        }
        log.frames["row"] = CGRect(
            origin: .zero,
            size: NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: row, height: 1000)))
        return log.frames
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

    /// A list 180 to 300 points wide leaves the row 140 to 260 (#1583).
    @Test(arguments: [140.0, 200, 260])
    func theTextNeverDisappears(row: Double) throws {
        for (date, others) in [("20. 12.", ["#projekt"]), ("20. 12. 14:30", ["#projekt", "#domov", "Every week"])] {
            let widths = widths(text: Self.text, date: date, priority: "!!!", others: others, row: row)
            #expect(try #require(widths[Self.text]) >= 59, "\(others)")
        }
    }

    private nonisolated static let longNote = "Renovation of the bathroom and kitchen"

    /// The text keeps the first line for itself, and nothing lies over anything else.
    @Test(arguments: [120.0, 140, 200, 260], ["Plan", longNote])
    func theDetailsGoUnderTheText(row: Double, note: String) throws {
        let others = ["#projekt", "#domov", "Every week"]
        let frames = frames(
            text: Self.text, date: "20. 12. 14:30", priority: "!!", others: others, note: note, row: row)
        let text = try #require(frames[Self.text])
        #expect(text.minX == 26 && text.maxX <= row)
        var parts = try (["20. 12. 14:30"] + others).map { try #require(frames[$0]) }
        parts.append(try #require(frames["note"]))
        #expect(parts.allSatisfy { $0.minY >= text.maxY - 0.5 && $0.maxX <= row + 0.5 })
        #expect(try #require(frames["row"]).height > 40)
        if row >= 200 {
            #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.maxX <= $1.minX })
        }
    }

    /// A long note name does not take the room of the date, and the last details are cut first.
    @Test func theSecondLineCutsTheDateLast() throws {
        func whole(_ row: CGFloat) throws -> [Bool] {
            let widths = frames(
                text: Self.text, date: "20. 12.", priority: "!!!", others: ["#projekt", "#domov"],
                note: Self.longNote, row: row
            ).mapValues(\.width)
            return try ["20. 12.", "#projekt", "#domov"].map { try #require(widths[$0]) >= natural($0) }
        }
        #expect(try whole(280) == [true, true, true])
        #expect(try whole(230) == [true, true, false])
        #expect(try whole(160) == [true, false, false])
    }

    /// The name of the note gives way to a set priority, but not to the invisible button of a task without one.
    @Test func aSetPriorityIsKeptBeforeTheNameOfTheNote() throws {
        func priorityWidth(_ priority: String?) throws -> CGFloat {
            let frames = frames(text: Self.text, date: "20. 12.", priority: priority, others: ["#projekt"], row: 140)
            return try #require(frames["priority"]).width
        }
        #expect(try priorityWidth("!!!") > 8)
        #expect(try priorityWidth(nil) == 0)
    }

    /// The row has one height above the limit and one below it, so it moves once when the list gets narrower.
    @Test(arguments: [text, "Short"], [["#projekt"], ["#projekt", "#domov", "Every week"]])
    func theRowChangesItsHeightOnce(text: String, others: [String]) throws {
        var heights: [CGFloat] = []
        for row in stride(from: 500.0, through: 100, by: -5) {
            let frames = frames(text: text, date: "20. 12.", priority: nil, others: others, row: row)
            let height = try #require(frames["row"]).height
            if heights.last != height { heights.append(height) }
        }
        #expect(heights.count == 2)
        #expect(heights.first == 26)
        #expect(try #require(heights.last) > 40)
    }

    /// The folder of a note is there only beside its whole name; the room left by a name that is not shown is not for it.
    @Test func theFolderNeverStandsWithoutTheName() throws {
        let note = "Renovation of the bathroom and kitchen"
        for row in Array(stride(from: 16.0, to: 48, by: 0.5)) + [80, 160, 240, 300] {
            let log = FrameLog()
            let host = NSHostingView(
                rootView: CutTextLayout {
                    part("Home/", log).truncationMode(.head)
                    part(note, log).truncationMode(.middle)
                })
            host.frame = CGRect(x: 0, y: 0, width: row, height: 30)
            for _ in 0..<2 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            }
            let folder = log.frames["Home/"]?.width ?? 0
            let name = log.frames[note]?.width ?? 0
            #expect(folder == 0 || name >= natural(note) - 1, "row \(row): folder \(folder), name \(name)")
        }
    }
}
#endif
