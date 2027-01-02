import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

// What More, the last item of the bottom bar of the iPhone, opens (docs/09, "iPhone"): a sheet over the bar with the
// places that are nowhere else, what is not needed all the time, the vault and Settings. It is a part of the screen
// and not a sheet of the system, so the bar stays under it and what it opens can come up at once. `PhoneTabs` shows
// what is chosen.

enum MoreChoice {
    case openVault(() async -> Void)
    case manageVaults
    case place(AppPlace)
    case agent
    case sync
    case trash
    case lockNotes
    case unlockNotes
    case settings
}

/// The sheet with the dimmed screen behind it; takes no touches while it is closed.
struct MoreLayer: View {
    let session: VaultSession
    let model: AppModel
    let places: [AppPlace]
    let isShown: Bool
    /// The sheet ends at the top of the bar.
    let barHeight: CGFloat
    let close: () -> Void
    /// Called after the sheet was closed.
    let choose: (MoreChoice) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            if isShown {
                // Over the bar too, so a second tap on More closes the sheet as any other tap beside it.
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: close)
                    .accessibilityLabel(Text("Close"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction(.default, close)
                    .transition(.opacity)
            }
            ZStack(alignment: .bottom) {
                if isShown {
                    MoreSheet(session: session, model: model, places: places, close: close, choose: choose)
                        .onDialogPalette()
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            // The sheet slides out from behind the bar; to the sides it reaches the edges of the screen.
            .mask { Rectangle().padding(.horizontal, -100) }
            .padding(.bottom, barHeight)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isShown ? .isModal : [])
        .accessibilityAction(.escape, close)
        .accessibilityHidden(!isShown)
    }
}

struct MoreSheet: View {
    let session: VaultSession
    let model: AppModel
    let places: [AppPlace]
    let close: () -> Void
    let choose: (MoreChoice) -> Void
    @State private var pulled: CGFloat = 0
    @Environment(\.themePalette) private var palette

    var body: some View {
        // A low screen and a large text size scroll; the handle then still takes the swipe down.
        ViewThatFits(in: .vertical) {
            VStack(spacing: 0) {
                handle
                rows
            }
            .highPriorityGesture(pull)
            VStack(spacing: 0) {
                handle.contentShape(Rectangle()).gesture(pull)
                ScrollView { rows }
            }
        }
        .frame(maxWidth: .infinity)
        .background {
            UnevenRoundedRectangle(
                topLeadingRadius: palette.radius(14), topTrailingRadius: palette.radius(14), style: .continuous
            )
            .fill(palette.background)
            .ignoresSafeArea(edges: .horizontal)
        }
        .offset(y: pulled)
        .padding(.top, 24)
    }

    private var handle: some View {
        Capsule().fill(palette.muted.opacity(0.5))
            .frame(width: 36, height: 5)
            .frame(maxWidth: .infinity)
            .padding(.top, 6).padding(.bottom, 10)
            .accessibilityHidden(true)
    }

    private var pull: some Gesture {
        DragGesture(minimumDistance: 15, coordinateSpace: .global)
            .onChanged { pulled = max(0, $0.translation.height) }
            .onEnded { drag in
                if drag.translation.height > 60 || drag.predictedEndTranslation.height > 160 {
                    close()
                } else {
                    withAnimation { pulled = 0 }
                }
            }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            if !places.isEmpty {
                ForEach(places, id: \.self) { place in
                    row(place.title, icon: place.icon) { pick(.place(place)) }
                }
                divider
            }
            row("Agent", icon: .agent) { pick(.agent) }
            if let service = session.sync { syncRow(service) }
            row("Trash", icon: .trash) { pick(.trash) }
            // Only in a vault with protected notes.
            switch session.locks.state {
            case .notConfigured: EmptyView()
            case .unlocked: row("Lock Notes", icon: .lock) { pick(.lockNotes) }
            case .locked: row("Unlock Notes…", icon: .unlock) { pick(.unlockNotes) }
            }
            divider
            vaultRow
            row("Settings", icon: .settings) { pick(.settings) }
        }
        .padding(.bottom, 10)
    }

    private var vaultRow: some View {
        Menu {
            let recents = model.listedRecents.filter { $0.id != session.vault.id }
            ForEach(recents) { recent in
                Button {
                    pick(.openVault { await model.open(recent: recent) })
                } label: {
                    Text(verbatim: recent.name)
                }
            }
            ForEach(model.unlistedVaults, id: \.self) { folder in
                Button {
                    pick(.openVault { await model.open(folder: folder) })
                } label: {
                    Text(verbatim: folder.lastPathComponent)
                }
            }
            if !recents.isEmpty || !model.unlistedVaults.isEmpty { Divider() }
            Button("Manage Vaults…") { pick(.manageVaults) }
        } label: {
            MoreRow(title: Text(verbatim: session.vault.name), icon: .vault) {
                AppIconView(.chevronsUpDown).foregroundStyle(palette.muted)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Vault"))
        .accessibilityValue(Text(verbatim: session.vault.name))
    }

    private func syncRow(_ service: SyncService) -> some View {
        Button {
            pick(.sync)
        } label: {
            MoreSyncRow(
                state: MenuSyncState(indicator: service.indicator, needsDecision: service.firstSyncQuestion != nil),
                lastRun: service.lastRun)
        }
        .buttonStyle(.plain)
    }

    private var divider: some View {
        ThinDivider(palette: palette).padding(.horizontal, 14).padding(.vertical, 6)
    }

    private func row(_ title: LocalizedStringKey, icon: AppIcon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            MoreRow(title: Text(title), icon: icon) { EmptyView() }
        }
        .buttonStyle(.plain)
    }

    private func pick(_ choice: MoreChoice) {
        close()
        choose(choice)
    }
}

/// A row of More: the icon, the title and what stands at the right.
struct MoreRow<Trailing: View>: View {
    let title: Text
    let icon: AppIcon
    @ViewBuilder let trailing: Trailing
    @Environment(\.themePalette) private var palette

    var body: some View {
        HStack(spacing: 10) {
            AppIconView(icon).foregroundStyle(palette.muted).iconColumn().accessibilityHidden(true)
            title.lineLimitForTextSize()
            Spacer(minLength: 4)
            trailing
        }
        .foregroundStyle(palette.text)
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// Sync with its state in words, which follow a run while the sheet is open.
struct MoreSyncRow: View {
    let state: MenuSyncState
    let lastRun: Date?
    @Environment(\.themePalette) private var palette

    var body: some View {
        ViewThatFits(in: .horizontal) {
            MoreRow(title: Text("Sync"), icon: .sync) { words }
            VStack(alignment: .leading, spacing: 0) {
                MoreRow(title: Text("Sync"), icon: .sync) { EmptyView() }
                words.padding(.horizontal, 18).padding(.bottom, 6)
            }
            .contentShape(Rectangle())
        }
    }

    private var words: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            Group {
                switch state {
                case .synced:
                    if let lastRun {
                        Text(lastRun, format: .relative(presentation: .named, unitsStyle: .abbreviated))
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
            .foregroundStyle(state.needsAttention ? palette.stateColors.danger : palette.muted)
        }
    }
}
