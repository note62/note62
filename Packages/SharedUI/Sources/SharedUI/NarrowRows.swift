#if canImport(AppKit)
import SwiftUI

/// A row that says less when it is narrow (#1566): the content gets a level, 0 with everything and the last one with
/// the least, and is drawn at the first level that fits. Unlike `ViewThatFits` it stays the same view when the level
/// changes, so a popover opened from the row stays open.
///
/// The other levels are measured in hidden copies; the second argument of the content is `true` for these.
public struct LevelRow<Content: View>: View {
    private let levels: Int
    private let content: (_ level: Int, _ isMeasured: Bool) -> Content
    @State private var widths: [Int: CGFloat] = [:]
    @State private var room: CGFloat?

    public init(levels: Int, @ViewBuilder content: @escaping (_ level: Int, _ isMeasured: Bool) -> Content) {
        self.levels = levels
        self.content = content
    }

    public var body: some View {
        content(Self.level(room: room, widths: widths, levels: levels), false)
            .frame(minWidth: 0, maxWidth: .infinity)
            .background(alignment: .leading) { copies }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { room = $0 })
    }

    private var copies: some View {
        ZStack {
            // The last level is taken when no other fits, so its width does not matter.
            ForEach(0..<max(0, levels - 1), id: \.self) { level in
                content(level, true)
                    .fixedSize()
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { widths[level] = $0 })
            }
        }
        .frame(width: 0, height: 0)
        .hidden()
        .disabled(true)
        .accessibilityHidden(true)
    }

    /// The first level that fits into the room; everything until the row is measured.
    static func level(room: CGFloat?, widths: [Int: CGFloat], levels: Int) -> Int {
        guard let room else { return 0 }
        return (0..<max(0, levels - 1)).first { (widths[$0] ?? 0) <= room + 0.5 } ?? max(0, levels - 1)
    }
}

/// The buttons at the bottom of a narrow popover (#1566): in one row with the first group on the left; when their
/// titles do not fit, the main ones stay in the first row and the others go under them; when the main ones do not fit
/// next to each other either, every button has its own row.
public struct ButtonRows<Side: View, Main: View>: View {
    private let side: Side
    private let main: Main

    public init(@ViewBuilder side: () -> Side, @ViewBuilder main: () -> Main) {
        self.side = side()
        self.main = main()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                side
                Spacer()
                main
            }
            VStack(alignment: .trailing, spacing: 8) {
                HStack { main }
                HStack { side }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            VStack(alignment: .trailing, spacing: 8) {
                main
                side
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
    }
}

/// A text with buttons on its right (#1566): the titles of the buttons are never cut, the text takes what is left.
public struct TextAndButtons<Message: View, Buttons: View>: View {
    private let message: Message
    private let buttons: Buttons

    public init(@ViewBuilder message: () -> Message, @ViewBuilder buttons: () -> Buttons) {
        self.message = message()
        self.buttons = buttons()
    }

    public var body: some View {
        HStack(spacing: 10) {
            message
            Spacer()
            HStack(spacing: 10) { buttons }.fixedSize(horizontal: true, vertical: false)
        }
    }
}
#endif
