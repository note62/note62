import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// What the sidebar shows; the ribbon picks it (docs/09).
enum SidebarSection: String, CaseIterable, Identifiable {
    case files
    case favorites
    case tasks
    case views
    case tags

    /// Where the main window keeps the section between launches.
    static let storageKey = "sidebarSection"

    var id: String { rawValue }

    var symbol: AppIcon {
        switch self {
        case .files: .folder
        case .favorites: .favorite
        case .tasks: .tasks
        case .views: .views
        case .tags: .tag
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .files: "Files"
        case .favorites: "Favorites"
        case .tasks: "Tasks"
        case .views: "Views"
        case .tags: "Tags"
        }
    }
}

/// The narrow strip of icons at the far left (docs/09): the sections of the sidebar, the search and the daily
/// note, and at the bottom the lock, the switch of the light and dark appearance and the settings. Its top is empty, at the height of the top bar, where the traffic lights
/// are. All icons are Lucide icons (`AppIcon`) of one weight.
struct RibbonView: View {
    static let width: CGFloat = 40

    let session: VaultSession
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

    var body: some View {
        VStack(spacing: 0) {
            // The line under the top bar runs on to the edge of the window, as the status bar does at the bottom.
            // The bar over the ribbon has the color of the top bar of the sidebar (one band across both).
            WindowDragArea().frame(height: WindowChrome.barHeight)
                .overlay(alignment: .bottom) { ThinDivider(palette: chrome) }
                .chromeArea(.toolbar)
            VStack(spacing: 2) {
                // Only for a home page that is a note which exists (the daily note has its own button below).
                if session.homeButtonPath != nil {
                    RibbonButton(
                        symbol: .home, label: "Home note", help: "Home note", isLit: session.isHomeNoteShown
                    ) {
                        session.openHomeNoteAndReveal()
                    }
                }
                sectionButton(.files, help: "Files")
                sectionButton(.favorites, help: "Favorites")
                RibbonButton(symbol: .search, label: "Search", help: "Search in Vault… (⌘K)") {
                    overlay = .search
                }
                sectionButton(.tasks, help: "Tasks")
                sectionButton(.views, help: "Views")
                if session.dailyNoteCommands.contains(.today) {
                    RibbonButton(
                        symbol: .dailyNote, label: "Daily Note", help: "Open today’s daily note (⌘D)",
                        isLit: session.isTodaysNoteShown
                    ) {
                        // A hidden sidebar stays hidden: its layer would close at once, because a note opens.
                        Task { await DailyNoteCommand.today.performAndReveal(in: session) }
                    }
                }
                sectionButton(.tags, help: "Tags")
                Spacer(minLength: 0)
                lockButton
                appearanceButton
                RibbonButton(symbol: .settings, label: "Settings", help: "Settings… (⌘,)") {
                    openSettings()
                }
            }
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        // The line to the sidebar starts under the traffic lights, which hang over it. It is a divider of the window
        // (the one of the line under the top bar and of the line to the note), not a line of the rail: the rail
        // would darken it to keep it visible on its own color.
        .overlay(alignment: .trailing) {
            ThinDivider(.vertical, palette: palettes.frame).padding(.top, WindowChrome.barHeight)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Ribbon"))
    }

    /// The lock of the locked notes, only in a vault that has the keys: open = the notes are unlocked (click locks
    /// them all, ⌘L), closed = locked (click opens the dialog that unlocks them).
    @ViewBuilder private var lockButton: some View {
        switch session.locks.state {
        case .notConfigured:
            EmptyView()
        case .unlocked:
            RibbonButton(symbol: .unlock, label: "Lock All", help: "Lock All (⌘L)") {
                session.lockNotes()
            }
        case .locked:
            RibbonButton(symbol: .lock, label: "Unlock All", help: "Unlock All…") {
                lockFlow = .unlockAll
            }
        }
    }

    /// Switches the window between the light and the dark appearance.
    private var appearanceButton: some View {
        let dark = colorScheme == .dark
        let label: LocalizedStringKey = dark ? "Switch to the light appearance" : "Switch to the dark appearance"
        return RibbonButton(symbol: dark ? .sun : .moon, label: label, help: label) {
            appearance.setMode(dark ? .light : .dark)
        }
    }

    private func sectionButton(_ item: SidebarSection, help: LocalizedStringKey) -> some View {
        RibbonButton(
            symbol: item.symbol, label: item.title, help: help, isSelected: shownSection == item
        ) {
            tapSection(item)
        }
    }
}

/// An icon of the ribbon: muted, with a hover tile; the selected one has the soft accent tile. A lit one (its note
/// is on screen) has the accent color only: the tile stays the sign of the section shown in the panel.
private struct RibbonButton: View {
    let symbol: AppIcon
    let label: LocalizedStringKey
    let help: LocalizedStringKey
    var isSelected = false
    var isLit = false
    let action: () -> Void
    @Environment(\.chrome) private var chrome
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            AppIconView(symbol, size: 16.5)
                .foregroundStyle(isSelected || isLit ? chrome.accentText : (hovering ? chrome.text : chrome.muted))
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(isSelected ? chrome.accentSoft : (hovering ? chrome.hover : .clear))
                )
                .frame(width: RibbonView.width, height: 32)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(Text(label))
        .accessibilityAddTraits(isSelected || isLit ? .isSelected : [])
    }
}

/// A small icon button of a sidebar header (new note, sort, ...): 26 pt, the same weight as the ribbon.
struct HeaderIconButton: View {
    let symbol: AppIcon
    let label: LocalizedStringKey
    var help: LocalizedStringKey?
    let action: () -> Void

    var body: some View {
        Button(action: action) { HeaderIcon(symbol: symbol) }
            .buttonStyle(.plain)
            .help(help ?? label)
            .accessibilityLabel(Text(label))
    }
}

/// The picture of a ``HeaderIconButton``, also the label of the menus in a header. The "add" icon is a square with a
/// plus (`AppIcon.add`), so it stands out from the other icons without a frame of its own.
struct HeaderIcon: View {
    let symbol: AppIcon
    @Environment(\.chrome) private var chrome
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        AppIconView(symbol, size: 15)
            .foregroundStyle(chrome.muted.opacity(isEnabled ? 1 : 0.4))
            .frame(width: 20, height: 20)
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering && isEnabled ? chrome.hover : .clear))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
