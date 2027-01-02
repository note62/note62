import SwiftUI

/// Marks the letters of a link in a drawn text with the index of its part, so that their place can be found.
private struct TaskLinkMark: TextAttribute {
    let index: Int
}

/// The text of a task with its links shown by their labels, in the accent color and, on the phone, underlined (docs/09).
///
/// The links are not links of SwiftUI: inside the button of a row those get no taps, and their long press shows a
/// preview instead of the menu of the row. `taskLinkButtons` puts the buttons over them.
public struct TaskLinkText: View {
    private let parts: [TaskTextPart]
    private let linkColor: Color
    private let underlined: Bool

    public init(_ parts: [TaskTextPart], linkColor: Color, underlined: Bool = true) {
        self.parts = parts
        self.linkColor = linkColor
        self.underlined = underlined
    }

    public var body: some View {
        // One text, not a stack: the lines break across the parts. The key has only placeholders, nothing to translate.
        var line = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: parts.count)
        for (index, part) in parts.enumerated() {
            let piece = Text(verbatim: part.text)
            line.appendInterpolation(
                part.isLink
                    ? piece.foregroundStyle(linkColor).underline(underlined)
                        .customAttribute(TaskLinkMark(index: index)) : piece)
        }
        return Text(LocalizedStringKey(stringInterpolation: line))
    }
}

/// Where a tap opens a link of the text.
struct TaskLinkArea: Equatable {
    /// The index of the part of the text.
    let index: Int
    var rect: CGRect

    /// How far the area reaches around the letters, so that a short label is easy to hit.
    static let reach = CGSize(width: 8, height: 7)

    /// `letters` (one for every line a link is on) made larger by `reach`, but never over another link: the room
    /// between two links is split in the middle.
    static func areas(around letters: [TaskLinkArea], reach: CGSize = reach) -> [TaskLinkArea] {
        letters.enumerated().map { position, own in
            let rect = own.rect
            var (left, right) = (rect.minX - reach.width, rect.maxX + reach.width)
            var (top, bottom) = (rect.minY - reach.height, rect.maxY + reach.height)
            for (other, area) in letters.enumerated() where other != position {
                let next = area.rect
                if next.minY < rect.midY, next.maxY > rect.midY {
                    if next.midX > rect.midX { right = min(right, (rect.maxX + next.minX) / 2) }
                    if next.midX < rect.midX { left = max(left, (rect.minX + next.maxX) / 2) }
                } else if next.midY > rect.midY {
                    bottom = min(bottom, max(rect.maxY, (rect.maxY + next.minY) / 2))
                } else {
                    top = max(top, min(rect.minY, (rect.minY + next.maxY) / 2))
                }
            }
            return TaskLinkArea(
                index: own.index, rect: CGRect(x: left, y: top, width: right - left, height: bottom - top))
        }
    }

    /// The letters of the links in the texts drawn in a view.
    @MainActor
    static func letters(in texts: Text.LayoutKey.Value, _ proxy: GeometryProxy) -> [TaskLinkArea] {
        var result: [TaskLinkArea] = []
        for text in texts {
            let origin = proxy[text.origin]
            for line in text.layout {
                var found: [TaskLinkArea] = []
                for run in line {
                    guard let index = run[TaskLinkMark.self]?.index else { continue }
                    let rect = run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y)
                    if let last = found.indices.last, found[last].index == index {
                        found[last].rect = found[last].rect.union(rect)
                    } else {
                        found.append(TaskLinkArea(index: index, rect: rect))
                    }
                }
                result += found
            }
        }
        return result
    }
}

extension View {
    /// Buttons over the links of every `TaskLinkText` in the view; a tap anywhere else goes to the view. VoiceOver
    /// does not see them: the row offers the links as its actions. For a finger the buttons reach around the letters;
    /// `lettersOnly` is for the pointer.
    public func taskLinkButtons(
        lettersOnly: Bool = false, open: @escaping (_ part: Int) -> Void
    ) -> some View {
        overlayPreferenceValue(Text.LayoutKey.self) { texts in
            GeometryReader { proxy in
                let areas = TaskLinkArea.areas(
                    around: TaskLinkArea.letters(in: texts, proxy), reach: lettersOnly ? .zero : TaskLinkArea.reach)
                ForEach(areas.indices, id: \.self) { position in
                    let area = areas[position]
                    Button {
                        open(area.index)
                    } label: {
                        Color.clear.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    #if os(macOS)
                    // Nothing to see, so no stop for the Tab key either.
                    .focusable(false)
                    .pointerStyle(.link)
                    #endif
                    .frame(width: area.rect.width, height: area.rect.height)
                    .offset(x: area.rect.minX, y: area.rect.minY)
                }
            }
            .accessibilityHidden(true)
        }
    }
}
