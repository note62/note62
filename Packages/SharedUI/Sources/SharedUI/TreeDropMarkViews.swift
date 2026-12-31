import SwiftUI
import ThemeKit

// The mark of the folder that takes what is dragged over the tree (docs/09, "Dragging over the tree", #1548).

extension ThemePalette {
    /// The colors of the mark on the background of the tree: the accent, made readable there like the accent of a part,
    /// and a tint of it that keeps the names of the rows readable (none when no tint does).
    var dropMarkColors: (border: RGBA, fill: RGBA) {
        let grounds = (paintsGradient ? gradientGrounds(of: .sidebar) : nil) ?? [base]
        let border = Self.readableAccent(members.accent, over: grounds, else: members.text)
        let names = [members.text, members.treeFolder, members.treeFile]
        let fill = [0.14, 0.08, 0.04].map { border.withAlpha($0) }.first { tint in
            let tinted = grounds.map { tint.composited(over: $0) }
            return names.allSatisfy { Self.worstRatio($0, on: tinted) >= Contrast.aaNormalText }
        }
        return (border, fill ?? border.withAlpha(0))
    }
}

/// One row of the marked area. Rows that follow each other make one frame: only the first has its top and only the last
/// its bottom.
struct TreeDropRowShape: InsettableShape {
    var part: TreeDropModel.RowPart
    var isOutline: Bool
    /// 6 pt on the scale of the theme.
    var radius: CGFloat
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> TreeDropRowShape {
        var shape = self
        shape.inset += amount
        return shape
    }

    func path(in rect: CGRect) -> Path {
        let left = rect.minX + inset
        let right = rect.maxX - inset
        let top = rect.minY + (part.isTop ? inset : 0)
        let bottom = rect.maxY - (part.isBottom ? inset : 0)
        let topRadius = part.isTop ? radius : 0
        let bottomRadius = part.isBottom ? radius : 0
        var path = Path()
        path.move(to: CGPoint(x: left, y: bottom - bottomRadius))
        path.addLine(to: CGPoint(x: left, y: top + topRadius))
        if part.isTop || !isOutline {
            path.addArc(
                tangent1End: CGPoint(x: left, y: top), tangent2End: CGPoint(x: right, y: top), radius: topRadius)
            path.addLine(to: CGPoint(x: right - topRadius, y: top))
            path.addArc(
                tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: bottom), radius: topRadius)
        } else {
            path.move(to: CGPoint(x: right, y: top))
        }
        path.addLine(to: CGPoint(x: right, y: bottom - bottomRadius))
        if part.isBottom || !isOutline {
            path.addArc(
                tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: left, y: bottom),
                radius: bottomRadius)
            path.addLine(to: CGPoint(x: left + bottomRadius, y: bottom))
            path.addArc(
                tangent1End: CGPoint(x: left, y: bottom), tangent2End: CGPoint(x: left, y: top), radius: bottomRadius)
        }
        return path
    }
}

/// The mark of a row of the tree: the tint is behind the row, the border over it, as the background of a selected row
/// may be opaque. It reads the model on its own, so the row is not drawn again.
struct TreeDropRowMark: View {
    let model: TreeDropModel
    let path: String
    /// What is between an open folder and its content instead of the row of the folder.
    var isBelowRow = false
    let isTint: Bool
    @Environment(\.themePalette) private var palette

    var body: some View {
        if let part = isBelowRow ? model.part(below: path) : model.part(ofRow: path) {
            let colors = palette.dropMarkColors
            ZStack {
                if isTint {
                    TreeDropRowShape(part: part, isOutline: false, radius: palette.radius(6)).fill(colors.fill.color)
                } else {
                    TreeDropRowShape(part: part, isOutline: true, radius: palette.radius(6)).inset(by: 1)
                        .stroke(colors.border.color, lineWidth: 2)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The mark of the whole tree: the items go to the root of the vault. The tint is behind the rows, the border over them.
struct TreeDropFrame: View {
    let model: TreeDropModel
    let isTint: Bool
    @Environment(\.themePalette) private var palette

    var body: some View {
        ZStack {
            if model.mark == .tree {
                let colors = palette.dropMarkColors
                let shape = palette.rect(8)
                if isTint {
                    shape.fill(colors.fill.color).padding(3)
                } else {
                    shape.strokeBorder(colors.border.color, lineWidth: 2).padding(3)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// The mark of a row of the tree, of the folder that takes what is dragged.
    /// - Parameter inset: the space at the sides of a row that is as wide as the screen.
    public func treeDropRowMark(
        _ model: TreeDropModel, path: String, isBelowRow: Bool = false, inset: CGFloat = 0
    ) -> some View {
        func mark(isTint: Bool) -> some View {
            TreeDropRowMark(model: model, path: path, isBelowRow: isBelowRow, isTint: isTint)
                .padding(.horizontal, inset)
        }
        return background { mark(isTint: true) }.overlay { mark(isTint: false) }
    }

    /// The mark around the whole tree. Belongs on the scrolling view, before its background.
    public func treeDropFrame(_ model: TreeDropModel, session: VaultSession) -> some View {
        background { TreeDropFrame(model: model, isTint: true) }
            .overlay { TreeDropFrame(model: model, isTint: false) }
            // A folder that opened or a synchronized change moves the end of the marked area.
            .onChange(of: session.rows) { model.refresh(in: session) }
    }

    /// Takes items of the app dropped at `place` of the tree and tells the model when they are over it.
    public func treeDrop(
        _ model: TreeDropModel, at place: TreeDropPlace, session: VaultSession,
        move: @escaping ([DraggedItem], String) -> Bool
    ) -> some View {
        dropDestination(for: DraggedItem.self) { items, _ in
            model.end()
            return move(items, session.dropFolder(at: place))
        } isTargeted: {
            model.hover(place, .items, isOver: $0, in: session)
        }
        .onDisappear { if case .row(let path) = place { model.rowDisappeared(path, in: session) } }
    }

    /// Takes files from outside of the app dropped at `place` of the tree (the Mac).
    public func treeFileDrop(
        _ model: TreeDropModel, at place: TreeDropPlace, session: VaultSession,
        copy: @escaping ([URL], String) -> Bool
    ) -> some View {
        dropDestination(for: URL.self) { urls, _ in
            model.end()
            return copy(urls, session.dropFolder(at: place))
        } isTargeted: {
            model.hover(place, .files, isOver: $0, in: session)
        }
    }
}
