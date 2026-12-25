import SwiftUI
import ThemeKit

/// A small window in the colors of a theme: the bar of icons, the sidebar and the page with a few lines of text. With
/// `right`, the right half shows the other appearance.
public struct WindowPreview: View {
    private let left: ThemePreviewColors
    private let right: ThemePreviewColors?

    public init(left: ThemePreviewColors, right: ThemePreviewColors? = nil) {
        self.left = left
        self.right = right
    }

    public var body: some View {
        ZStack {
            Window(colors: left)
            if let right {
                Window(colors: right)
                    .mask(alignment: .trailing) {
                        GeometryReader { proxy in
                            Rectangle().frame(width: proxy.size.width / 2).frame(
                                maxWidth: .infinity, alignment: .trailing)
                        }
                    }
            }
        }
        .accessibilityHidden(true)
    }

    private struct Window: View {
        let colors: ThemePreviewColors

        /// A column of the small window: flat, or the gradient of the theme.
        private func fill(_ top: RGBA, _ bottom: RGBA?) -> LinearGradient {
            LinearGradient(colors: [top.color, (bottom ?? top).color], startPoint: .top, endPoint: .bottom)
        }

        var body: some View {
            GeometryReader { proxy in
                let width = proxy.size.width
                HStack(spacing: 0) {
                    VStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { index in
                            Circle().fill(index == 0 ? colors.accent.color : colors.muted.color.opacity(0.6))
                                .frame(width: 4, height: 4)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 6)
                    .frame(width: max(width * 0.08, 8))
                    .frame(maxHeight: .infinity)
                    .background(fill(colors.rail, colors.railBottom))
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(0..<4, id: \.self) { index in
                            Capsule().fill(colors.muted.color.opacity(0.5))
                                .frame(width: width * (index.isMultiple(of: 2) ? 0.14 : 0.1), height: 2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(6)
                    .frame(width: width * 0.24, alignment: .leading)
                    .frame(maxHeight: .infinity)
                    .background(fill(colors.sidebar, colors.sidebarBottom))
                    VStack(alignment: .leading, spacing: 4) {
                        Capsule().fill(colors.text.color).frame(width: width * 0.3, height: 3)
                        Capsule().fill(colors.accent.color).frame(width: width * 0.18, height: 2)
                        ForEach(0..<3, id: \.self) { index in
                            Capsule().fill(colors.muted.color)
                                .frame(width: width * (index == 2 ? 0.25 : 0.45), height: 2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(colors.background.color)
                }
            }
        }
    }
}
