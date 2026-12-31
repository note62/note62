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
    let choose: (RailItem) -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage(RibbonLabels.storageKey) private var showsLabels = RibbonLabels.shownByDefault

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
        .overlay(alignment: .trailing) { ThinDivider(.vertical, palette: palette).ignoresSafeArea() }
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
            .frame(width: width - 4)
            .frame(minHeight: TabletRailMetrics.minItemHeight + (showsLabels ? 8 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(lit ? palette.tabletRailLit : palette.muted)
        .accessibilityLabel(Text(verbatim: item.label))
        .accessibilityValue(needsAttention ? Text("Synchronization needs attention") : Text(""))
        .accessibilityAddTraits(lit ? .isSelected : [])
        .accessibilityShowsLargeContentViewer {
            AppIconView(item.icon)
            Text(verbatim: item.label)
        }
    }
}
