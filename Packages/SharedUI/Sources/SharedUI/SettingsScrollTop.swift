import SwiftUI

/// The top of the scrolled parts of the Settings window (docs/09, #1677): the list of the sections and every pane.
///
/// The gap above the content, and the row that names the vault, belong to what is scrolled. So the scroll view starts
/// at the lower edge of the title bar and the content is cut there, not under a strip of its own.
struct SettingsScrollTop<Notice: View>: ViewModifier {
    @ViewBuilder let notice: Notice
    /// How far the content is scrolled; the gap and the notice go with it.
    @State private var scrolled: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentOffset.y + $0.contentInsets.top
            } action: { _, offset in
                scrolled = offset
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    Color.clear.frame(height: SettingsWindowLayout.paneTopInset)
                    notice
                }
                .offset(y: -scrolled)
            }
            .clipped()
    }
}

extension View {
    /// The gap above the content of a scrolled part of the Settings window, scrolled with it.
    public func settingsScrollTop() -> some View {
        modifier(SettingsScrollTop { EmptyView() })
    }

    /// The gap and the `notice` below it, both scrolled with the content.
    public func settingsScrollTop(@ViewBuilder notice: () -> some View) -> some View {
        modifier(SettingsScrollTop(notice: notice))
    }
}
