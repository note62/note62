import SharedUI
import SwiftUI

// What keeps lists, rows and sheets usable at the accessibility sizes of the text (Dynamic Type, docs/09). At the
// sizes below them everything looks as it does without these.

extension View {
    /// `limit` lines, but the whole text at the accessibility sizes: what is cut there cannot be read at all.
    func lineLimitForTextSize(_ limit: Int = 1) -> some View {
        modifier(TextSizeLineLimit(limit: limit))
    }

    /// A column of the icons of a list: `width` points, wider when the icon (`icon` points at Large) outgrows it.
    func iconColumn(_ width: CGFloat = 22, icon: CGFloat = AppIcon.bodySize) -> some View {
        modifier(IconColumn(width: width, icon: icon))
    }

    /// The detents of a sheet that is half high: full height at the accessibility sizes, where half of the screen
    /// does not hold the content. The content must scroll then (`ScrollsAtLargeText`).
    func mediumDetentForTextSize() -> some View {
        modifier(TextSizeDetent())
    }
}

/// Scrolls its content at the accessibility sizes, so that no control ends up out of reach.
struct ScrollsAtLargeText<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if textSize.isAccessibilitySize {
            ScrollView { content }
        } else {
            content
        }
    }
}

private struct TextSizeLineLimit: ViewModifier {
    let limit: Int
    @Environment(\.dynamicTypeSize) private var textSize

    func body(content: Content) -> some View {
        content.lineLimit(textSize.isAccessibilitySize ? nil : limit)
    }
}

private struct IconColumn: ViewModifier {
    let width: CGFloat
    @ScaledMetric private var icon: CGFloat

    init(width: CGFloat, icon: CGFloat) {
        self.width = width
        _icon = ScaledMetric(wrappedValue: icon, relativeTo: .body)
    }

    func body(content: Content) -> some View {
        content.frame(width: max(width, icon))
    }
}

private struct TextSizeDetent: ViewModifier {
    @Environment(\.dynamicTypeSize) private var textSize

    func body(content: Content) -> some View {
        content.presentationDetents(textSize.isAccessibilitySize ? [.large] : [.medium])
            .flatSheet()
    }
}
