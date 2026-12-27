import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

// The menu behind the three lines of the first screens of the iPhone (docs/09, "iPhone"): a panel from the left with
// the vaults, what is not needed all the time, and Settings at the bottom. `PhoneTabs` shows what is chosen.

/// The menu button of a first screen (`nil` in the environment where there is no menu).
struct PlaceMenuButton {
    var needsAttention: Bool
    var open: () -> Void
}

extension EnvironmentValues {
    @Entry var placeMenu: PlaceMenuButton?
}

private struct PlaceMenuToolbar: ViewModifier {
    @Environment(\.placeMenu) private var menu
    @Environment(\.themePalette) private var palette

    func body(content: Content) -> some View {
        content.toolbar {
            if let menu {
                FlatToolbarItem(placement: .topBarLeading) {
                    Button(action: menu.open) {
                        AppIconView(.menu)
                            .overlay(alignment: .topTrailing) {
                                if menu.needsAttention {
                                    Circle().fill(palette.danger).frame(width: 8, height: 8).offset(x: 3, y: -3)
                                }
                            }
                    }
                    .accessibilityLabel(Text("Menu"))
                    .accessibilityValue(menu.needsAttention ? Text("Synchronization needs attention") : Text(""))
                }
            }
        }
    }
}

extension View {
    /// The menu button on the left of the bar of a first screen.
    func placeMenuButton() -> some View { modifier(PlaceMenuToolbar()) }
}

enum PlaceMenuChoice {
    case openVault(() async -> Void)
    case manageVaults
    case place(AppPlace)
    case views
    case agent
    case sync
    case trash
    case lockNotes
    case unlockNotes
    case settings
}

struct PlaceMenuPanel: View {
    let session: VaultSession
    let model: AppModel
    let close: () -> Void
    /// Called after the menu was closed.
    let choose: (PlaceMenuChoice) -> Void
    @Environment(\.themePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PhoneBarChoice.storageKey) private var barChoice = ""

    private var places: [AppPlace] {
        PhoneBarChoice(stored: barChoice)
            .menu(hasHomePage: session.homeButtonPath != nil, dailyNotes: session.dailyNotesEnabled)
    }

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                panel
                    .frame(width: min(320, proxy.size.width * 0.85))
                    .background(palette.chrome.ignoresSafeArea())
                    .overlay(alignment: .trailing) { ThinDivider(.vertical, palette: palette).ignoresSafeArea() }
                    .accessibilityElement(children: .contain)
                    .accessibilityAddTraits(.isModal)
                    .accessibilityAction(.escape, close)
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture(perform: close)
                    .accessibilityLabel(Text("Close Menu"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction(.default, close)
            }
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 30).onEnded { drag in
                if drag.translation.width < -50 && abs(drag.translation.height) < 80 { close() }
            }
        )
        .transition(reduceMotion ? .opacity : .move(edge: .leading))
    }

    private var panel: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    vaults
                    divider
                    ForEach(places, id: \.self) { place in
                        row(place.title, icon: place.icon) { pick(.place(place)) }
                    }
                    row("Views", icon: .views) { pick(.views) }
                    divider
                    row("Agent", icon: .agent) { pick(.agent) }
                    if let service = session.sync { syncRow(service) }
                    row("Trash", icon: .trash) { pick(.trash) }
                    protectionRow
                }
                .padding(.vertical, 8)
            }
            divider
            row("Settings", icon: .settings) { pick(.settings) }
                .padding(.bottom, 8)
        }
    }

    @ViewBuilder private var vaults: some View {
        SectionTitle("Vault").padding(.horizontal, 16).padding(.vertical, 6)
        ForEach(model.listedRecents) { recent in
            vaultRow(recent.name, isOpen: recent.id == session.vault.id) { await model.open(recent: recent) }
        }
        ForEach(model.unlistedVaults, id: \.self) { folder in
            vaultRow(folder.lastPathComponent, isOpen: false) { await model.open(folder: folder) }
        }
        Button {
            pick(.manageVaults)
        } label: {
            Text("Manage Vaults…")
                .foregroundStyle(palette.muted)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func vaultRow(_ name: String, isOpen: Bool, open: @escaping () async -> Void) -> some View {
        Button {
            if isOpen { close() } else { pick(.openVault(open)) }
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: name)
                    .fontWeight(isOpen ? .semibold : .regular)
                    .lineLimitForTextSize()
                Spacer(minLength: 4)
                // On the right, so that the names of all rows stay aligned.
                if isOpen { AppIconView(.check).accessibilityHidden(true) }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isOpen ? palette.accentText : palette.text)
        .background(RowBackground(selected: isOpen))
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private func syncRow(_ service: SyncService) -> some View {
        let state = MenuSyncState(indicator: service.indicator, needsDecision: service.firstSyncQuestion != nil)
        return Button {
            pick(.sync)
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    rowLabel("Sync", icon: .sync)
                    Spacer(minLength: 4)
                    syncText(state, lastRun: service.lastRun)
                }
                VStack(alignment: .leading, spacing: 2) {
                    rowLabel("Sync", icon: .sync)
                    syncText(state, lastRun: service.lastRun)
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.text)
    }

    private func syncText(_ state: MenuSyncState, lastRun: Date?) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            Group {
                switch state {
                case .synced:
                    if let lastRun {
                        Text(lastRun, format: .relative(presentation: .named))
                    } else {
                        Text("Synchronized")
                    }
                case .off: Text("Sync Off")
                case .syncing: Text("Syncing…")
                case .needsDecision: Text("Sync Needs Your Decision")
                case .failed: Text("Sync Error")
                case .conflicts: Text("Sync Conflicts")
                case .incomplete: Text("Not Fully Synchronized")
                }
            }
            .font(.footnote)
            .foregroundStyle(state.needsAttention ? palette.danger : palette.muted)
        }
    }

    /// Only in a vault with protected notes.
    @ViewBuilder private var protectionRow: some View {
        switch session.locks.state {
        case .notConfigured: EmptyView()
        case .unlocked: row("Lock Notes", icon: .lock) { pick(.lockNotes) }
        case .locked: row("Unlock Notes…", icon: .unlock) { pick(.unlockNotes) }
        }
    }

    private var divider: some View {
        ThinDivider(palette: palette).padding(.horizontal, 16).padding(.vertical, 8)
    }

    private func rowLabel(_ title: LocalizedStringKey, icon: AppIcon) -> some View {
        HStack(spacing: 10) {
            AppIconView(icon).foregroundStyle(palette.accentText).iconColumn().accessibilityHidden(true)
            Text(title)
        }
    }

    private func row(_ title: LocalizedStringKey, icon: AppIcon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            rowLabel(title, icon: icon)
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.text)
    }

    private func pick(_ choice: PlaceMenuChoice) {
        close()
        choose(choice)
    }
}
