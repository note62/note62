import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// What the sidebar shows; the ribbon picks it (docs/09).
enum SidebarSection: String, CaseIterable, Identifiable {
    case files
    case favorites
    case recent
    case tasks
    case views
    case journals
    case tags

    /// Where the main window keeps the section between launches.
    static let storageKey = "sidebarSection"

    var id: String { rawValue }

    var symbol: AppIcon {
        switch self {
        case .files: .folder
        case .favorites: .favorite
        case .recent: .history
        case .tasks: .tasks
        case .views: .views
        case .journals: .journal
        case .tags: .tag
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .files: "Files"
        case .favorites: "Favorites"
        case .recent: "Recent"
        case .tasks: "Tasks"
        case .views: "Views"
        case .journals: "Journals"
        case .tags: "Tags"
        }
    }
}

/// The narrow strip of icons at the far left (docs/09): the sections of the sidebar, the search and the daily
/// note, and at the bottom the lock, the switch of the light and dark appearance and the settings. Its top is empty,
/// at the height of the top bar, where the traffic lights are. All icons are Lucide icons (`AppIcon`) of one weight,
/// with a short name under each one unless the user turned the labels off (`RibbonLabels`). Items that do not fit
/// the height of the window scroll.
struct RibbonView: View {
    let session: VaultSession
    let isFullScreen: Bool
    /// The section the panel shows now, docked or in the layer; `nil` while only the ribbon is visible.
    let shownSection: SidebarSection?
    /// A click on the icon of a section (`SidebarLayout.tapSection`).
    let tapSection: (SidebarSection) -> Void
    @Binding var overlay: WindowOverlay?
    @Binding var lockFlow: LockFlow?
    @Environment(\.chrome) private var chrome
    @Environment(\.windowPalettes) private var palettes
    @Environment(\.openSettings) private var openSettings
    @Environment(AppearanceModel.self) private var appearance
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(RibbonLabels.storageKey) private var showsLabels = RibbonLabels.shownByDefault

    private var metrics: RibbonMetrics {
        RibbonMetrics(showsLabels: showsLabels, style: chrome.style, isFullScreen: isFullScreen)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            GeometryReader { space in
                ScrollView(.vertical, showsIndicators: false) {
                    // At least as high as the room, so that the last items sit at the bottom.
                    items.frame(minHeight: space.size.height, alignment: .top)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(width: metrics.width)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .contextMenu { Toggle(RibbonLabels.title, isOn: $showsLabels) }
        // The line to the sidebar starts under the traffic lights, which hang over it, unless the ribbon runs under
        // them. It is a divider of the window (the one of the line under the top bar and of the line to the note), not
        // a line of the rail: the rail would darken it to keep it visible on its own color.
        .overlay(alignment: .trailing) {
            WindowLine(.vertical, palette: palettes.frame)
                .padding(.top, metrics.runsToTop ? 0 : WindowChrome.barHeight)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Ribbon"))
    }

    /// The top, where the traffic lights are. A theme may let the ribbon run up to it (`toolbar.from: sidebar`).
    @ViewBuilder private var topBar: some View {
        if metrics.runsToTop {
            WindowDragArea().frame(height: WindowChrome.barHeight)
        } else {
            // The line under the top bar runs on to the edge of the window, as the status bar does at the bottom.
            // The bar over the ribbon has the color of the top bar of the sidebar (one band across both).
            WindowDragArea().frame(height: WindowChrome.barHeight)
                .overlay(alignment: .bottom) { WindowLine(palette: chrome) }
                .chromeArea(.toolbar)
        }
    }

    private var items: some View {
        VStack(spacing: 2) {
            // Only for a home page that is a note which exists (the daily note has its own button below).
            if session.homeButtonPath != nil {
                RibbonButton(
                    symbol: .home, item: .home, name: "Home note", help: "Home note", isLit: session.isHomeNoteShown
                ) {
                    session.openHomeNoteAndReveal()
                }
            }
            sectionButton(.files, .files, help: "Files")
            sectionButton(.favorites, .favorites, help: "Favorites")
            sectionButton(.recent, .recent, help: "Recent")
            RibbonButton(symbol: .search, item: .search, name: "Search", help: "Search in Vault… (⌘K)") {
                overlay = .search
            }
            sectionButton(.tasks, .tasks, help: "Tasks")
            sectionButton(.views, .views, help: "Views")
            if session.dailyNoteCommands.contains(.today) {
                RibbonButton(
                    symbol: .dailyNote, item: .dailyNote, name: "Daily Note",
                    help: "Open today’s daily note (⌘D)", isLit: session.isTodaysNoteShown
                ) {
                    // A hidden sidebar stays hidden: its layer would close at once, because a note opens.
                    Task { await DailyNoteCommand.today.performAndReveal(in: session) }
                }
            }
            sectionButton(.journals, .journals, help: "Journals")
            sectionButton(.tags, .tags, help: "Tags")
            Spacer(minLength: 0)
            lockButton
            appearanceButton
            RibbonButton(symbol: .settings, item: .settings, name: "Settings", help: "Settings… (⌘,)") {
                openSettings()
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
        .frame(width: metrics.width)
    }

    /// The lock of the locked notes, only in a vault that has the keys: open = the notes are unlocked (click locks
    /// them all, ⌘L), closed = locked (click opens the dialog that unlocks them).
    @ViewBuilder private var lockButton: some View {
        switch session.locks.state {
        case .notConfigured:
            EmptyView()
        case .unlocked:
            RibbonButton(symbol: .unlock, item: .lockAll, name: "Lock All", help: "Lock All (⌘L)") {
                session.lockNotes()
            }
        case .locked:
            RibbonButton(symbol: .lock, item: .unlockAll, name: "Unlock All", help: "Unlock All…") {
                lockFlow = .unlockAll
            }
        }
    }

    /// Switches the window between the light and the dark appearance.
    private var appearanceButton: some View {
        let dark = colorScheme == .dark
        let label: LocalizedStringKey = dark ? "Switch to the light appearance" : "Switch to the dark appearance"
        return RibbonButton(
            symbol: dark ? .sun : .moon, item: dark ? .lightAppearance : .darkAppearance, name: label, help: label
        ) {
            appearance.setMode(dark ? .light : .dark)
        }
    }

    private func sectionButton(
        _ section: SidebarSection, _ item: RibbonItem, help: LocalizedStringKey
    ) -> some View {
        RibbonButton(
            symbol: section.symbol, item: item, name: section.title, help: help, isSelected: shownSection == section
        ) {
            tapSection(section)
        }
    }
}

/// An item of the ribbon: the icon, with its short name under it unless the labels are off. Muted, with a hover tile;
/// the selected one has the soft accent tile, or what the theme chose instead (`ribbon.item`: a tile from edge to
/// edge, a stripe at the edge, or the accent color only). A lit one (its note is on screen) has the accent color only:
/// the mark stays the sign of the section shown in the panel.
private struct RibbonButton: View {
    let symbol: AppIcon
    /// The short name under the icon.
    let item: RibbonItem
    /// The full name, which VoiceOver reads instead of the icon and the label.
    let name: LocalizedStringKey
    let help: LocalizedStringKey
    var isSelected = false
    var isLit = false
    let action: () -> Void
    @Environment(\.chrome) private var chrome
    @AppStorage(RibbonLabels.storageKey) private var showsLabels = RibbonLabels.shownByDefault
    @State private var hovering = false

    private var metrics: RibbonMetrics { RibbonMetrics(showsLabels: showsLabels, style: chrome.style) }

    private var color: Color {
        if isSelected {
            switch metrics.item {
            case .tile, .full: return chrome.accentText
            case .stripe: return chrome.muted
            case .plain: return chrome.ribbonLit
            }
        }
        return isLit ? chrome.ribbonLit : (hovering ? chrome.text : chrome.muted)
    }

    private var tile: Color {
        if isSelected { return [.tile, .full].contains(metrics.item) ? chrome.accentSoft : .clear }
        return hovering ? chrome.hover : .clear
    }

    var body: some View {
        Button(action: action) {
            content
                .foregroundStyle(color)
                .background(RibbonTile(tile, palette: chrome, radius: 7, inset: metrics.tileInset))
                .frame(width: metrics.width)
                .overlay(alignment: .leading) {
                    if isSelected, metrics.item == .stripe {
                        Rectangle().fill(chrome.ribbonStripe).frame(width: RibbonMetrics.stripeWidth)
                    }
                }
                .padding(.vertical, 1)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(isSelected || isLit ? .isSelected : [])
    }

    @ViewBuilder private var content: some View {
        if showsLabels {
            VStack(spacing: 2) {
                AppIconView(symbol, size: metrics.iconSize)
                Text(verbatim: item.label)
                    .font(chrome.font(metrics.labelSize, isSelected ? .semibold : .regular))
                    .lineLimit(1)
                    // A font of a theme may be wider than the system one.
                    .minimumScaleFactor(metrics.labelMinimumScale)
            }
            .frame(width: metrics.itemSize.width, height: metrics.itemSize.height)
        } else {
            AppIconView(symbol, size: metrics.iconSize)
                .frame(width: metrics.itemSize.width, height: metrics.itemSize.height)
        }
    }
}

/// A small icon button of a sidebar header (new note, sort, ...): 26 pt, the same weight as the ribbon.
struct HeaderIconButton: View {
    let symbol: AppIcon
    let label: LocalizedStringKey
    var help: LocalizedStringKey?
    /// A button for a new note, which a theme may fill with its prominent color.
    var isNew = false
    let action: () -> Void

    var body: some View {
        Button(action: action) { HeaderIcon(symbol: symbol, isNew: isNew) }
            .buttonStyle(.plain)
            .help(help ?? label)
            .accessibilityLabel(Text(label))
    }
}

/// The picture of a ``HeaderIconButton``, also the label of the menus in a header. The "add" icon is a square with a
/// plus (`AppIcon.add`), so it stands out from the other icons without a frame of its own.
struct HeaderIcon: View {
    let symbol: AppIcon
    var isNew = false
    @Environment(\.chrome) private var chrome
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        if isNew {
            NewButtonIcon(chrome, size: 26, radius: 6, icon: AppIconView(symbol, size: 15)) { plain }
        } else {
            plain
        }
    }

    private var plain: some View {
        AppIconView(symbol, size: 15)
            .foregroundStyle(chrome.muted.opacity(isEnabled ? 1 : 0.4))
            .frame(width: 20, height: 20)
            .frame(width: 26, height: 26)
            .background(chrome.rect(6).fill(hovering && isEnabled ? chrome.hover : .clear))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
