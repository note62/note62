import SharedUI
import SwiftUI
import ThemeKit

// The rail at the left edge of the iPad (docs/09, "iPad"): flat, in the colors of the theme, with a short name under
// each icon unless the labels are off (`RibbonLabels`). The items are `RailItem`.

extension RailItem {
    var icon: AppIcon {
        switch self {
        case .home: .home
        case .today: .calendar
        case .notes: .note
        case .tasks: .tasks
        case .journals: .journal
        case .tags: .tag
        case .search: .search
        case .favorites: .favorite
        case .recent: .history
        case .views: .views
        case .sync: .sync
        case .settings: .settings
        }
    }
}

struct TabletRail: View {
    let session: VaultSession
    /// What the column beside the rail shows.
    let section: ContentSection
    /// The column is on screen, beside the rail.
    let columnShown: Bool
    let choose: (RailItem) -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage(RibbonLabels.storageKey) private var showsLabels = RibbonLabels.shownByDefault

    private var colors: ThemePalette.TabletRail { palette.tabletRail(columnShown: columnShown) }

    /// The space between an item and each edge of the rail.
    private let inset: CGFloat = 2

    private var width: CGFloat { TabletRailMetrics.width(showsLabels: showsLabels) }

    private var syncState: MenuSyncState? {
        session.sync.map { MenuSyncState(indicator: $0.indicator, needsDecision: $0.firstSyncQuestion != nil) }
    }

    var body: some View {
        GeometryReader { space in
            ScrollView(.vertical, showsIndicators: false) {
                // At least as high as the room, so that the last items sit at the bottom.
                items.frame(minHeight: space.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: width)
        // Items that scroll must not go under the clock where the rail ends below it.
        .clipShape(RailClip(top: colors.startsBelowClock ? 0 : 200))
        .overlay(alignment: .trailing) {
            WindowLine(.vertical, palette: palette)
                .ignoresSafeArea(edges: colors.startsBelowClock ? [.horizontal, .bottom] : .all)
        }
        .contentShape(Rectangle())
        .rowContextMenu(title: RibbonLabels.title, icon: .leftPanelOpen) {
            Toggle(RibbonLabels.title, isOn: $showsLabels)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isTabBar)
    }

    private var items: some View {
        VStack(spacing: 2) {
            ForEach(
                RailItem.places(hasHomePage: session.homeButtonPath != nil, dailyNotes: session.dailyNotesEnabled),
                id: \.self
            ) { item in
                button(item)
            }
            Spacer(minLength: 8)
            ForEach(RailItem.bottom(hasSync: session.sync != nil), id: \.self) { item in
                button(item)
            }
        }
        .padding(.vertical, 6)
        .frame(width: width)
    }

    private func button(_ item: RailItem) -> some View {
        let lit = item.isLit(
            column: section, isHomeNoteShown: session.isHomeNoteShown, isTodaysNoteShown: session.isTodaysNoteShown)
        let active = item.isActive(column: section)
        let needsAttention = item == .sync && syncState?.needsAttention == true
        return Button {
            choose(item)
        } label: {
            VStack(spacing: 2) {
                AppIconView(item.icon)
                    .overlay(alignment: .topTrailing) {
                        if needsAttention {
                            Circle().fill(palette.danger).frame(width: 8, height: 8).offset(x: 3, y: -3)
                        }
                    }
                // At the largest sizes the names do not fit: the large content viewer names the items.
                if showsLabels && !textSize.isAccessibilitySize {
                    Text(verbatim: item.label)
                        .font(.caption2)
                        .fontWeight(lit ? .semibold : .regular)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(width: width - 2 * inset)
            .frame(minHeight: TabletRailMetrics.minItemHeight + (showsLabels ? 8 : 0))
            .background {
                if active, let tile = colors.tile {
                    RibbonTile(tile, palette: palette, radius: 8, inset: inset)
                }
            }
            .overlay(alignment: .leading) {
                // At the edge of the rail, which the item does not reach.
                if active, let stripe = colors.stripe {
                    Rectangle().fill(stripe).frame(width: RibbonMetrics.stripeWidth).offset(x: -inset)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(active ? colors.active : lit ? colors.lit : palette.muted)
        .accessibilityLabel(Text(verbatim: item.label))
        .accessibilityValue(needsAttention ? Text("Synchronization needs attention") : Text(""))
        .accessibilityAddTraits(lit ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            AppIconView(item.icon)
            Text(verbatim: item.label)
        }
    }
}

/// The rail without what is over its top, in the space of the clock; the sides and the bottom are not cut.
private struct RailClip: Shape {
    /// How much over the top is shown.
    let top: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(
            CGRect(
                x: rect.minX - 100, y: rect.minY - top, width: rect.width + 200, height: rect.height + top + 200))
    }
}

/// What the rail is painted with. Behind the clock is the color of what is beside it.
private struct TabletRailBackground: ViewModifier {
    let columnShown: Bool
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        let rail = palette.tabletRail(columnShown: columnShown)
        content
            .environment(\.themePalette, rail.palette)
            .background(rail.fill.style, ignoresSafeAreaEdges: rail.top == nil ? .all : [.horizontal, .bottom])
            .background(rail.top ?? .clear, ignoresSafeAreaEdges: .all)
    }
}

extension View {
    /// From outside, so that the rail itself reads the colors of the part.
    func tabletRailBackground(columnShown: Bool) -> some View {
        modifier(TabletRailBackground(columnShown: columnShown))
    }
}
