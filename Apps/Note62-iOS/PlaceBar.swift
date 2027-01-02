import SharedUI
import SwiftUI
import ThemeKit
import UIKit

// The bottom bar of the iPhone (docs/09, "iPhone"): a flat bar of the app in the colors of the theme, not the tab bar
// of the system. The places are `AppPlace`.

extension AppPlace {
    var title: LocalizedStringKey {
        switch self {
        case .home: "Home"
        case .today: "Today"
        case .notes: "Notes"
        case .tasks: "Tasks"
        case .journals: "Journals"
        case .favorites: "Favorites"
        case .recent: "Recent"
        case .tags: "Tags"
        case .views: "Views"
        case .search: "Search"
        }
    }

    var icon: AppIcon {
        switch self {
        case .home: .home
        case .today: .calendar
        case .notes: .note
        case .tasks: .tasks
        case .journals: .journal
        case .favorites: .favorite
        case .recent: .history
        case .tags: .tag
        case .views: .views
        case .search: .search
        }
    }
}

extension NotesSection {
    var title: LocalizedStringKey { place?.title ?? "Files" }
    var icon: AppIcon { place?.icon ?? .folder }
}

struct PlaceBar: View {
    let places: [AppPlace]
    /// `nil`: what is on screen has no item here, so More is marked.
    let active: AppPlace?
    /// Also called for the active place, which then goes back to its first screen.
    let choose: (AppPlace) -> Void
    /// The synchronization has a problem or waits for the person.
    let needsAttention: Bool
    /// More is not a place: it opens its sheet over the bar.
    let openMore: () -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize

    private var colors: ThemePalette.BottomBar { palette.bottomBar }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(places, id: \.self) { place in
                button(place.title, icon: place.icon, isActive: place == active) { choose(place) }
            }
            button("More", icon: .more, isActive: active == nil, hasDot: needsAttention, action: openMore)
                .accessibilityValue(needsAttention ? Text("Synchronization needs attention") : Text(""))
        }
        .padding(.horizontal, 4)
        .background(colors.background.ignoresSafeArea())
        .overlay(alignment: .top) { WindowLine(palette: palette) }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }

    private func button(
        _ title: LocalizedStringKey, icon: AppIcon, isActive: Bool, hasDot: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                AppIconView(icon)
                    .overlay(alignment: .topTrailing) {
                        if hasDot {
                            Circle().fill(isActive ? colors.activeDot : colors.dot)
                                .frame(width: 8, height: 8).offset(x: 3, y: -3)
                        }
                    }
                // At the largest sizes the labels do not fit: the large content viewer names the places.
                if !textSize.isAccessibilitySize {
                    Text(title)
                        .font(.caption2)
                        .fontWeight(isActive ? .semibold : .regular)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 49)
            // Inside the item, which keeps its height and stays a target as a whole.
            .background {
                if isActive, let tile = colors.tile {
                    palette.rect(8).fill(tile).padding(.horizontal, 2).padding(.vertical, 3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isActive ? colors.active : colors.palette.muted)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            AppIconView(icon)
            Text(title)
        }
    }
}

/// Whether the keyboard of the screen is up.
struct KeyboardPresence: ViewModifier {
    @Binding var isShown: Bool

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                isShown = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                isShown = false
            }
    }
}
