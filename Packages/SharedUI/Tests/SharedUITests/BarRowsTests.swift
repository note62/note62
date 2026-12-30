#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing

@testable import SharedUI

@MainActor private final class FrameLog {
    var frames: [String: CGRect] = [:]
}

/// The rows over the tasks and in the bar of a view, laid out without a window (#1579).
@MainActor
@Suite struct BarRowsTests {
    private func lay(_ view: some View, width: CGFloat) {
        let root = view.frame(width: width, height: 200, alignment: .topLeading).coordinateSpace(.named("root"))
        let host = NSHostingView(rootView: root)
        host.frame = CGRect(x: 0, y: 0, width: width, height: 200)
        for _ in 0..<2 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
    }

    private func logged(_ view: some View, _ name: String, _ log: FrameLog) -> some View {
        view.onGeometryChange(
            for: CGRect.self, of: { $0.frame(in: .named("root")) }, action: { log.frames[name] = $0 })
    }

    /// Four chips 100 points wide, the last one lower than the others.
    private func chips(width: CGFloat, isCentered: Bool) -> [CGRect] {
        let log = FrameLog()
        lay(
            FlowRows(spacing: 10, rowSpacing: 8, isCentered: isCentered) {
                ForEach(0..<4, id: \.self) { index in
                    logged(Color.clear.frame(width: 100, height: index == 3 ? 20 : 24), "\(index)", log)
                }
            }, width: width)
        return (0..<4).compactMap { log.frames["\($0)"] }
    }

    @Test func chipsThatFitStayInOneRow() {
        let frames = chips(width: 430, isCentered: true)
        #expect(frames.map(\.minX) == [0, 110, 220, 330])
        #expect(frames.map(\.minY) == [0, 0, 0, 2])
        #expect(chips(width: 430, isCentered: false).map(\.minY) == [0, 0, 0, 0])
    }

    @Test func aChipThatDoesNotFitStartsANewRow() {
        let frames = chips(width: 429, isCentered: false)
        #expect(frames.map(\.minX) == [0, 110, 220, 0])
        #expect(frames.map(\.minY) == [0, 0, 0, 32])
        #expect(chips(width: 215, isCentered: false).map(\.minY) == [0, 0, 32, 32])
    }

    /// The name of a folder can be longer than the view is wide.
    @Test func aChipIsNeverWiderThanTheRow() throws {
        let log = FrameLog()
        lay(
            FlowRows(spacing: 10) {
                logged(Color.clear.frame(width: 50, height: 24), "first", log)
                logged(
                    Text(verbatim: "The name of a folder that is much longer than the whole view").lineLimit(1), "long",
                    log)
            }, width: 160)
        let long = try #require(log.frames["long"])
        #expect(long.minX == 0)
        #expect(long.minY == 34)
        #expect(long.width <= 160 && long.width > 100)
    }

    /// The title needs 100 points, the choice 60 and its label 80.
    @Test(arguments: [
        (260.0, true, false), (230, false, false), (160, true, true), (120, false, true),
    ])
    func theChoiceLosesItsLabelAndThenGoesUnderTheTitle(width: Double, showsLabel: Bool, isUnder: Bool) throws {
        let log = FrameLog()
        lay(
            TitleAndChoice {
                logged(Text(verbatim: "T").frame(width: 100, height: 20), "title", log)
            } choice: { showsLabel in
                HStack(spacing: 0) {
                    if showsLabel { logged(Text(verbatim: "L").frame(width: 80, height: 20), "label", log) }
                    logged(Text(verbatim: "C").frame(width: 60, height: 20), "choice", log)
                }
            }, width: width)
        let title = try #require(log.frames["title"])
        let choice = try #require(log.frames["choice"])
        #expect(title.minX == 0)
        #expect((log.frames["label"] != nil) == showsLabel)
        #expect((choice.minY > title.maxY) == isUnder)
        #expect(isUnder ? log.frames["label", default: choice].minX == 0 : choice.maxX == width)
    }

    /// With room to spare a button is still only as wide as its text; a long text is cut at the limit.
    @Test func aLimitedTextIsAsWideAsItNeeds() throws {
        let log = FrameLog()
        lay(
            HStack(spacing: 0) {
                logged(WidthLimit(140) { Text(verbatim: "status").lineLimit(1) }, "short", log)
                logged(
                    WidthLimit(140) { Text(verbatim: "a property with quite a long name").lineLimit(1) }, "long", log)
                Spacer(minLength: 0)
            }, width: 600)
        let natural = NSHostingView(rootView: Text(verbatim: "status").fixedSize()).fittingSize.width
        #expect(try #require(log.frames["short"]).width == natural)
        let long = try #require(log.frames["long"]).width
        #expect(long <= 140 && long > 100)
    }
}
#endif
