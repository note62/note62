import Foundation
import SwiftUI
import Testing
import ThemeKit
import VaultKit

@testable import SharedUI

/// Holds the opening of a folder back until the test lets it through.
private final class OpeningGate: @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (waiting: 0, passed: false)

    var waiting: Int { lock.withLock { counts.waiting } }
    func open() { lock.withLock { counts.passed = true } }

    func pass() async throws {
        lock.withLock { counts.waiting += 1 }
        while !lock.withLock({ counts.passed }) { try await Task.sleep(for: .milliseconds(5)) }
    }
}

/// Where the items dragged over the tree will land (docs/09, #1548).
@MainActor
@Suite struct TreeDropTests {
    private let drag = RunningTreeDrag()

    private func withSession(_ body: @MainActor (VaultSession) async throws -> Void) async throws {
        let folder = try TempFolder()
        for path in ["Home.md", "Plan.md", "Work/A.md", "Work/B.md", "Work/Deep/E.md", "Work/Zeta.md", "Other/C.md"] {
            try folder.write(path, "Text.\n")
        }
        let session = try await makeIndexedSession(folder)
        defer { withExtendedLifetime(folder) { session.stop() } }
        session.setExpanded("Work", true)
        try await body(session)
    }

    private func item(_ path: String, _ session: VaultSession, selection: [String] = []) -> DraggedItem {
        DraggedItem(vault: session.vault.id, path: path, selection: selection)
    }

    // MARK: - The target

    @Test func theFolderThatTakesTheItemIsMarked() async throws {
        try await withSession { session in
            let home = item("Home.md", session)
            #expect(session.dropMark(at: .row("Work"), dragging: home) == .folder("Work"))
            #expect(session.dropMark(at: .row("Work/Deep"), dragging: home) == .folder("Work/Deep"))
            #expect(session.dropMark(at: .row("Work/A.md"), dragging: home) == .contents(of: "Work"))
            #expect(session.dropMark(at: .row("Work/Deep/E.md"), dragging: home) == .contents(of: "Work/Deep"))
            let inside = item("Work/A.md", session)
            #expect(session.dropMark(at: .row("Plan.md"), dragging: inside) == .tree)
            #expect(session.dropMark(at: .space, dragging: inside) == .tree)
        }
    }

    @Test func aDropThatWouldDoNothingIsNotMarked() async throws {
        try await withSession { session in
            let work = item("Work", session)
            for path in ["Work", "Work/A.md", "Work/Deep", "Work/Deep/E.md", "Home.md"] {
                #expect(session.dropMark(at: .row(path), dragging: work) == nil, "\(path)")
            }
            #expect(session.dropMark(at: .space, dragging: work) == nil)
            #expect(session.dropMark(at: .row("Other"), dragging: work) == .folder("Other"))
            let note = item("Work/A.md", session)
            for path in ["Work", "Work/A.md", "Work/B.md"] {
                #expect(session.dropMark(at: .row(path), dragging: note) == nil, "\(path)")
            }
            #expect(session.dropMark(at: .row("Work/Deep"), dragging: note) == .folder("Work/Deep"))
            // An item of another vault, also one with the same path, and one that is gone.
            #expect(
                session.dropMark(at: .row("Other"), dragging: DraggedItem(vault: UUID(), path: "Home.md")) == nil)
            #expect(session.dropMark(at: .row("Other"), dragging: item("Gone.md", session)) == nil)
        }
    }

    /// The Mac takes the selection of the tree, the iPad sends it with the item.
    @Test(arguments: [true, false])
    func ofASelectionOneItemThatMovesIsEnough(isSent: Bool) async throws {
        try await withSession { session in
            @MainActor func dragging(_ paths: [String]) -> DraggedItem {
                if isSent { return item(paths[0], session, selection: paths) }
                session.clearSelection()
                for path in paths { session.toggleSelection(path) }
                return item(paths[0], session)
            }
            let mixed = dragging(["Work/A.md", "Home.md"])
            #expect(session.dropMark(at: .row("Work"), dragging: mixed) == .folder("Work"))
            #expect(session.dropMark(at: .space, dragging: mixed) == .tree)
            let same = dragging(["Work/A.md", "Work/B.md"])
            #expect(session.dropMark(at: .row("Work/Zeta.md"), dragging: same) == nil)
            // The note goes with its folder, so it does not move to the root on its own.
            let nested = dragging(["Work", "Work/A.md"])
            #expect(session.dropMark(at: .space, dragging: nested) == nil)
            #expect(session.dropMark(at: .row("Work/Deep"), dragging: nested) == nil)
            #expect(session.dropMark(at: .row("Other"), dragging: nested) == .folder("Other"))
        }
    }

    @Test func filesFromOutsideAreMarkedEverywhere() async throws {
        try await withSession { session in
            #expect(session.dropMark(at: .row("Work"), dragging: nil) == .folder("Work"))
            #expect(session.dropMark(at: .row("Work/A.md"), dragging: nil) == .contents(of: "Work"))
            #expect(session.dropMark(at: .row("Home.md"), dragging: nil) == .tree)
            #expect(session.dropMark(at: .space, dragging: nil) == .tree)
        }
    }

    // MARK: - The drag

    @Test func theMarkFollowsTheDragAndGoesAway() async throws {
        try await withSession { session in
            let model = TreeDropModel(drag: drag, wait: nil)
            // The start of the drag was not seen.
            model.hover(.row("Work"), .items, isOver: true, in: session)
            #expect(model.mark == nil)
            model.end()
            _ = drag.start(item("Home.md", session))
            // The next row may report before the one that was left, and the space may be under both.
            model.hover(.space, .items, isOver: true, in: session)
            #expect(model.mark == nil)
            model.hover(.row("Work"), .items, isOver: true, in: session)
            model.hover(.row("Work/A.md"), .items, isOver: true, in: session)
            model.hover(.row("Work"), .items, isOver: false, in: session)
            #expect(model.mark == .contents(of: "Work"))
            model.hover(.row("Work/A.md"), .items, isOver: false, in: session)
            #expect(model.mark == nil)
            // The files do not care for the item of the last drag.
            model.hover(.space, .items, isOver: false, in: session)
            model.hover(.space, .files, isOver: true, in: session)
            #expect(model.mark == .tree)
            model.end()
            #expect(model.mark == nil)
            // The tree scrolled and the row under the drag is gone.
            model.hover(.row("Other"), .items, isOver: true, in: session)
            #expect(model.mark == .folder("Other"))
            model.rowDisappeared("Work", in: session)
            #expect(model.mark == .folder("Other"))
            model.rowDisappeared("Other", in: session)
            #expect(model.mark == nil)
        }
    }

    @Test func theRowsOfTheMarkedContentMakeOneFrame() async throws {
        try await withSession { session in
            let model = TreeDropModel(drag: drag, wait: nil)
            _ = drag.start(item("Home.md", session))
            model.hover(.row("Work/B.md"), .items, isOver: true, in: session)
            @MainActor func parts() -> [String] {
                session.rows.compactMap { row in
                    guard let part = model.part(ofRow: row.id) else { return nil }
                    return row.id + (part.isTop ? " top" : "") + (part.isBottom ? " bottom" : "")
                }
            }
            #expect(parts() == ["Work top", "Work/Deep", "Work/A.md", "Work/B.md", "Work/Zeta.md bottom"])
            #expect(model.part(below: "Work") == .init(isTop: false, isBottom: false))
            #expect(model.part(below: "Other") == nil)
            // A change of the tree under the drag moves the end.
            session.sortOrder = .nameDescending
            model.refresh(in: session)
            #expect(parts().first == "Work top" && parts().last == "Work/A.md bottom" && parts().count == 5)
            model.hover(.row("Work"), .items, isOver: true, in: session)
            #expect(parts() == ["Work top bottom"])
            #expect(model.part(below: "Work") == nil)
        }
    }

    // MARK: - Opening a folder

    @Test func aClosedFolderOpensWhenTheDragStays() async throws {
        try await withSession { session in
            let gate = OpeningGate()
            let model = TreeDropModel(drag: drag) { try await gate.pass() }
            _ = drag.start(item("Home.md", session))
            model.hover(.row("Other"), .items, isOver: true, in: session)
            #expect(await eventually { gate.waiting == 1 })
            #expect(!session.isExpanded("Other"))
            gate.open()
            #expect(await eventually { session.isExpanded("Other") })
            #expect(model.mark == .folder("Other"))
            #expect(session.isExpanded("Work"))
        }
    }

    @Test(arguments: ["leaves", "drops", "scrolls", "moves on"])
    func theOpeningIsCancelled(how: String) async throws {
        try await withSession { session in
            let gate = OpeningGate()
            let model = TreeDropModel(drag: drag) { try await gate.pass() }
            model.hover(.row("Other"), .files, isOver: true, in: session)
            #expect(await eventually { gate.waiting == 1 })
            switch how {
            case "leaves": model.hover(.row("Other"), .files, isOver: false, in: session)
            case "drops": model.end()
            case "scrolls": model.rowDisappeared("Other", in: session)
            default: model.hover(.row("Home.md"), .files, isOver: true, in: session)
            }
            gate.open()
            try await Task.sleep(for: .milliseconds(60))
            #expect(!session.isExpanded("Other"))
        }
    }

    @Test func whatCannotOpenDoesNotWait() async throws {
        try await withSession { session in
            let gate = OpeningGate()
            let model = TreeDropModel(drag: drag) { try await gate.pass() }
            // An open folder, a file, the space and the dragged folder itself.
            for place in [TreeDropPlace.row("Work"), .row("Home.md"), .space] {
                model.hover(place, .files, isOver: true, in: session)
                model.end()
            }
            _ = drag.start(item("Other", session))
            model.hover(.row("Other"), .items, isOver: true, in: session)
            // The iPhone and the iPad open nothing.
            let still = TreeDropModel(drag: drag, wait: nil)
            still.hover(.row("Other"), .files, isOver: true, in: session)
            try await Task.sleep(for: .milliseconds(60))
            #expect(gate.waiting == 0)
            #expect(!session.isExpanded("Other"))
        }
    }

    // MARK: - The look

    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func theMarkIsReadableInEveryTheme(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        // The accent of the user may be close to the background.
        for accent in [nil, RGBA(hex: "#FFF5CC"), RGBA(hex: "#101828")] {
            let page = ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: accent, options: [:]))
            for palette in [page, page.scoped(to: .sidebar)] {
                let grounds = (palette.paintsGradient ? palette.gradientGrounds(of: .sidebar) : nil) ?? [palette.base]
                let colors = palette.dropMarkColors
                #expect(ThemePalette.worstRatio(colors.border, on: grounds) >= Contrast.aaLargeText)
                guard colors.fill.alpha > 0 else { continue }
                let tinted = grounds.map { colors.fill.composited(over: $0) }
                for name in [palette.members.text, palette.members.treeFolder, palette.members.treeFile] {
                    #expect(ThemePalette.worstRatio(name, on: tinted) >= Contrast.aaNormalText)
                }
            }
        }
    }

    #if canImport(AppKit)
    /// The background of a selected row is opaque in some themes: the border is over it, the tint behind it.
    @Test func theBorderIsOverTheBackgroundOfASelectedRow() async throws {
        try await withSession { session in
            let model = TreeDropModel(drag: drag, wait: nil)
            model.hover(.row("Other"), .files, isOver: true, in: session)
            let size = CGSize(width: 90, height: 24)
            let host = NSHostingView(
                rootView: Color(red: 1, green: 0, blue: 0).frame(width: size.width, height: size.height)
                    .treeDropRowMark(model, path: "Other"))
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: image)
            func red(_ x: Int) throws -> CGFloat {
                try #require(image.colorAt(x: x, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB)).redComponent
            }
            #expect(try red(image.pixelsWide / 2) > 0.9)
            #expect(try red(image.pixelsWide / 90) < 0.6)
        }
    }

    /// The item is remembered when the system asks for it at the start of a drag, never by drawing the row.
    @Test func drawingARowStartsNoDrag() async throws {
        let item = DraggedItem(vault: UUID(), path: "A.md")
        let host = NSHostingView(rootView: Text(verbatim: "A").draggable(drag.start(item)).frame(width: 90, height: 24))
        host.frame = CGRect(x: 0, y: 0, width: 90, height: 24)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(drag.item == nil)
    }
    #endif
}
