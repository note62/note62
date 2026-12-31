import AppKit
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// The top bar of the middle column (docs/09), at the very top of the window: the tabs in the style of Obsidian (fixed
/// width, thin lines between those that are not active, × shows on the active tab and on hover) and, on the right, the
/// list of all tabs and the button of the right panel. The active tab is the surface of the note with round top
/// corners; a theme can make it a tab with a line under it or a pill (`style.tab`). Empty space of the bar drags the
/// window.
struct TabBarView: View {
    let session: VaultSession
    @AppStorage(RibbonLabels.storageKey) private var ribbonShowsLabels = RibbonLabels.shownByDefault
    /// The sidebar is docked: the traffic lights hang over it, not over the tabs.
    let sidebarVisible: Bool
    @Binding var agentPanelVisible: Bool
    let isFullScreen: Bool
    @Environment(\.chrome) private var chrome
    @Environment(\.windowPalettes) private var palettes
    @Environment(SupportModel.self) private var support

    private var tabs: some View {
        HStack(alignment: .bottom, spacing: 0) {
            ForEach(Array(session.tabs.enumerated()), id: \.element.id) { index, tab in
                let isActive = tab.id == session.activeTabID
                let nextIsActive = index + 1 < session.tabs.count && session.tabs[index + 1].id == session.activeTabID
                TabItemView(
                    tab: tab, session: session, isActive: isActive,
                    // A thin line separates the tabs that are not active; none touches the active one.
                    showsSeparator: !isActive && !nextIsActive && index + 1 < session.tabs.count,
                    activate: { session.activateTab(tab.id) },
                    close: { session.closeTab(tab.id) },
                    closeOthers: { session.closeOtherTabs(keeping: tab.id) },
                    canCloseOthers: session.tabs.count > 1,
                    keep: { session.keepTab(tab.id) },
                    move: { session.moveTab(tab.id, by: $0) }
                )
                .id(tab.id)
            }
        }
    }

    private var ribbon: RibbonMetrics {
        RibbonMetrics(showsLabels: ribbonShowsLabels, style: chrome.style, isFullScreen: isFullScreen)
    }

    /// Brings the active tab into view (after the layout of the new tabs, hence the extra turn).
    private func reveal(in proxy: ScrollViewProxy) {
        guard let id = session.activeTabID else { return }
        Task { @MainActor in proxy.scrollTo(id) }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            // The tabs are as wide as they are; when they do not fit they scroll and the active tab is always
            // brought into view. While they fit, the space after them is the bar itself (it drags the window).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    tabs
                    Spacer(minLength: 0)
                }
                ScrollViewReader { proxy in
                    // The tabs sit at the bottom of the bar like the fitting ones (a scroll view puts its content at
                    // the top); not clipped below, so the active tab reaches 1 pt under the bar and covers its line,
                    // but clipped at the sides, so tabs scrolled out do not draw over the buttons next to them.
                    ScrollView(.horizontal, showsIndicators: false) {
                        tabs.frame(height: WindowChrome.barHeight, alignment: .bottom)
                    }
                    .frame(height: WindowChrome.barHeight)
                    .scrollClipDisabled()
                    .mask { Rectangle().padding(.bottom, -1) }
                    .onAppear { reveal(in: proxy) }
                    .onChange(of: session.activeTabID) { reveal(in: proxy) }
                    .onChange(of: session.tabs.count) { reveal(in: proxy) }
                }
            }
            // The reminder of the voluntary support (docs/23): between the tabs and the buttons, which keep their place.
            SupportBadge(model: support, palette: chrome, panelPalette: palettes.frame)
                .frame(height: WindowChrome.barHeight - 1)
            HStack(spacing: 0) {
                tabList
            }
            .frame(height: WindowChrome.barHeight - 1)
            // While the right panel is open, its own bar has the button that hides it.
            if !agentPanelVisible {
                HeaderIconButton(
                    symbol: .rightPanel, label: "Show Right Panel", help: "Show or hide the right panel (⇧⌘A)"
                ) {
                    agentPanelVisible = true
                }
                .frame(height: WindowChrome.barHeight - 1)
            }
        }
        // The traffic lights hang over the bar while the sidebar is hidden.
        .padding(.leading, sidebarVisible ? 8 : ribbon.tabBarLeading)
        .padding(.trailing, 8)
        .frame(height: WindowChrome.barHeight)
        .background { WindowDragArea() }
        .background(alignment: .bottom) { WindowLine(palette: chrome) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Tabs"))
        .onAppear { support.promptIfDue() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            support.promptIfDue()
        }
    }

    /// The list of all tabs: a long row of tabs scrolls, so the list gets to every one of them.
    private var tabList: some View {
        Menu {
            ForEach(session.tabs) { tab in
                Toggle(
                    TabItemView.title(of: tab, session: session, limit: 40),
                    isOn: Binding(
                        get: { tab.id == session.activeTabID }, set: { _ in session.activateTab(tab.id) }))
            }
        } label: {
            HeaderIcon(symbol: .chevronDown)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(session.tabs.isEmpty)
        .help("Show all tabs")
        .accessibilityLabel(Text("All Tabs"))
    }
}

private struct TabItemView: View {
    let tab: NoteTab
    let session: VaultSession
    let isActive: Bool
    let showsSeparator: Bool
    let activate: () -> Void
    let close: () -> Void
    let closeOthers: () -> Void
    let canCloseOthers: Bool
    let keep: () -> Void
    let move: (_ places: Int) -> Void
    /// How far the tab is dragged along the bar.
    @GestureState private var dragged: CGFloat = 0
    @Environment(\.chrome) private var frame
    @Environment(\.windowPalettes) private var palettes
    @Environment(\.itemActions) private var itemActions
    @Environment(\.lockFlowBinding) private var lockFlow
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false

    private var shape: ThemeStyle.Tab { frame.style.tab }
    /// The top corners of a tab.
    private var radius: CGFloat { chrome.radius(8) }

    /// The active tab is one sheet with the content under it, so it has the colors of the page (the note surface);
    /// the other tabs, and the active one when it is no sheet, stay in the colors of the frame.
    private var chrome: ChromePalette {
        isActive ? palettes.palette(for: .activeTab(session.columnContent)) : frame
    }

    /// The title and the icon of a tab that shows a view: a view of tasks has its localized name, a saved view its own.
    private var viewSymbol: AppIcon? {
        // The tab that shows a file from outside the vault is named after the file, whatever it held before.
        if session.externalFile != nil, isActive { return nil }
        switch tab.view {
        case .tasks(let kind): return TaskViewTitle.symbol(kind)
        case .saved: return .table
        case .journal: return .journal
        case .habit: return .target
        case .draft(let id)?: return session.draftModel(id).map { ViewText.symbol(of: $0.definition.layout) } ?? .table
        case nil: return nil
        }
    }

    static func title(of tab: NoteTab, session: VaultSession, limit: Int = 24) -> String {
        if session.externalFile != nil, tab.id == session.activeTabID {
            return shortened(session.noteTabTitle(of: tab), limit: limit)
        }
        switch tab.view {
        case .tasks(let kind): return shortened(TaskViewTitle.string(kind), limit: limit)
        case .saved(let name): return shortened(name, limit: limit)
        case .habit(let path):
            let file = VaultPath.name(of: path)
            return shortened(file.lowercased().hasSuffix(".md") ? String(file.dropLast(3)) : file, limit: limit)
        case .journal(let path): return shortened(VaultPath.name(of: path), limit: limit)
        case .draft(let id):
            return shortened(session.draftTitle(id), limit: limit)
        case nil: break
        }
        return shortened(session.noteTabTitle(of: tab), limit: limit)
    }

    /// A long title loses the middle, so that a tab is as wide as its title (up to 24 characters).
    static func shortened(_ title: String, limit: Int = 24) -> String {
        guard title.count > limit else { return title }
        let head = (limit - 1) / 2 + (limit - 1) % 2
        let tail = limit - 1 - head
        return title.prefix(head) + "…" + title.suffix(tail)
    }

    /// Every tab is as wide as the others; a long title is cut at the end.
    static let width: CGFloat = 148

    var body: some View {
        HStack(spacing: 6) {
            if let viewSymbol {
                AppIconView(viewSymbol, size: 12).accessibilityHidden(true)
            }
            Text(Self.title(of: tab, session: session, limit: 200))
                .italic(tab.isTemporary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) {
                AppIconView(.close, size: 10)
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(hovering ? chrome.hover : .clear))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(chrome.muted)
            .opacity(isActive || hovering ? 1 : 0)
            .help("Close tab (⌘W)")
            .accessibilityLabel(Text("Close Tab"))
        }
        .chromeFont(12.5, isActive ? .medium : .regular)
        .foregroundStyle(isActive ? chrome.text : chrome.muted)
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .padding(.top, shape == .pill ? 0 : 3)
        // A pill stands in the middle of the bar, the other tabs at its bottom.
        .frame(width: Self.width, height: WindowChrome.barHeight - (shape == .pill ? 0 : 5))
        .background { tabBackground }
        .overlay(alignment: .trailing) {
            if showsSeparator && !hovering {
                ThinDivider(.vertical, palette: chrome).frame(height: 14).padding(.bottom, shape == .pill ? 0 : 2)
            }
        }
        .contentShape(Rectangle())
        // The second click of a double-click keeps a temporary tab; the first one does not wait for it.
        .onTapGesture {
            let double = NSApp.currentEvent.clickCountOfMouseUp >= 2
            activate()
            if double { keep() }
        }
        .offset(x: dragged)
        .zIndex(dragged == 0 ? 0 : 1)
        // A tab dragged along the bar moves by as many places as it passed; all tabs are as wide as each other.
        .gesture(
            DragGesture(minimumDistance: 8, coordinateSpace: .global)
                .updating($dragged) { value, state, _ in state = value.translation.width }
                .onEnded { move(Int(($0.translation.width / Self.width).rounded())) }
        )
        .help(
            tab.isTemporary
                ? Text("Temporary tab: the next note replaces it. Double-click to keep it.") : Text(verbatim: "")
        )
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Close Tab", action: close)
            Button("Close Other Tabs", action: closeOthers).disabled(!canCloseOthers)
            if let path = tab.path {
                Divider()
                let list = NoteActionList(session: session, items: itemActions, lockFlow: lockFlow)
                NoteActionButtons(actions: list.actions(for: path), place: .tabMenu)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(tab.isTemporary ? Text("Temporary tab") : Text(verbatim: ""))
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, activate)
    }

    @ViewBuilder private var tabBackground: some View {
        switch shape {
        case .sheet where isActive: sheet
        case .underline where isActive:
            // At the bottom of the bar, over its line.
            Rectangle().fill(chrome.tabUnderline).frame(height: 3).frame(maxHeight: .infinity, alignment: .bottom)
        case .sheet, .underline:
            UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius).fill(
                hovering ? chrome.hover : .clear)
        case .pill:
            chrome.rect(8)
                .fill(isActive ? chrome.areaBackground : (hovering ? chrome.hover : .clear))
                .padding(.vertical, 6)
                .padding(.horizontal, 1)
        }
    }

    /// The active tab is the surface of the note: the same color, round top corners and a line around its top and
    /// sides. It reaches 1 pt lower than the bar and covers the line under it, so it runs into the bar of the note
    /// below it with no line between them.
    private var sheet: some View {
        UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius)
            .fill(chrome.areaBackground)
            .overlay {
                // The line of the bar goes around the tab, so it is as thick (`style.lines`).
                let width = WindowLine.thickness(
                    frame.style.lines, increasedContrast: contrast == .increased, displayScale: displayScale)
                if width > 0 { TabOutline(radius: radius).stroke(chrome.divider, lineWidth: width) }
            }
            // The line on the top edge (`tab.active.indicator`): transparent unless the theme sets it. It fades out in
            // the round top corners.
            .overlay { TabTopLine(color: chrome.parts.tabActiveIndicator, radius: radius) }
            .padding(.bottom, -1)
    }
}

/// The line around the active tab: up one side, over the round top corners and down the other side, open at the
/// bottom where the tab runs into the note.
private struct TabOutline: Shape {
    let radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let inset = rect.insetBy(dx: 0.5, dy: 0.5)
        var path = Path()
        path.move(to: CGPoint(x: inset.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: inset.minX, y: inset.minY + radius))
        path.addArc(
            center: CGPoint(x: inset.minX + radius, y: inset.minY + radius), radius: radius,
            startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.addLine(to: CGPoint(x: inset.maxX - radius, y: inset.minY))
        path.addArc(
            center: CGPoint(x: inset.maxX - radius, y: inset.minY + radius), radius: radius,
            startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: CGPoint(x: inset.maxX, y: rect.maxY))
        return path
    }
}
