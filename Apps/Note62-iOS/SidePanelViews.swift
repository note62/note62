import EditorKit
import SharedUI
import SwiftUI

// The panel beside the note on a wide iPad and the sheets everywhere else (docs/09). Which one, and what is open, is
// `SidePanelModel`; the views of the parts are the same in both.

/// The sheets; the outline and the links share one with its own tabs.
private enum SidePanelSheetKind: String, Identifiable {
    case linksAndOutline
    case properties
    case agent

    var id: String { rawValue }

    init(_ part: SidePanelPart) {
        switch part {
        case .outline, .links: self = .linksAndOutline
        case .properties: self = .properties
        case .agent: self = .agent
        }
    }
}

/// Presents the outline, the links, the properties and the agent as `panel` says.
struct SidePanelPresentation: ViewModifier {
    let panel: SidePanelModel
    let session: VaultSession
    let agent: AgentSheetHost
    let host: PreviewHost
    /// The view mode on screen.
    let mode: ViewMode
    let isPhone: Bool
    /// Runs after any of the sheets is gone.
    let onSheetDismiss: () -> Void
    /// What a tap in a sheet asked for, done once the sheet is gone: the editor takes it when nothing covers it.
    @State private var afterSheet: (() -> Void)?
    @State private var windowWidth: CGFloat?
    /// The width the panel was presented with; while it is up the user drags it.
    @State private var presentedWidth = SidePanelPolicy.defaultWidth
    @SceneStorage("scene.sidePanel") private var stored = ""
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.openURL) private var openURL

    private var place: SidePanelPlace? {
        SidePanelPolicy.place(isPhone: isPhone, isRegularWidth: sizeClass == .regular, windowWidth: windowWidth)
    }

    func body(content: Content) -> some View {
        content
            .inspector(isPresented: showsPanel) {
                SidePanelColumn(
                    panel: panel, session: session, agent: agent, reveal: reveal, openLink: open
                )
                .inspectorColumnWidth(
                    min: SidePanelPolicy.widthRange.lowerBound, ideal: presentedWidth,
                    max: SidePanelPolicy.widthRange.upperBound
                )
                .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { panel.resize(to: $0) })
            }
            // Outside the inspector: the width of the whole window.
            .onGeometryChange(for: CGFloat.self, of: { $0.size.width }, action: { windowWidth = $0 })
            .sheet(item: shownSheet, onDismiss: runAfterSheet) { kind in
                Group {
                    switch kind {
                    case .linksAndOutline:
                        LinksAndOutlineSheet(
                            session: session,
                            tab: Binding(get: { panel.part }, set: { panel.show($0) }),
                            close: { target in
                                if let target { reveal(target) } else { panel.close() }
                            })
                    case .properties:
                        NotePropertiesSheet(session: session, panel: panel) { target in
                            if let target { open(target) }
                            panel.close()
                        }
                    case .agent: AgentSheet(model: agent.panel, settings: agent.settings, session: session)
                    }
                }
                .onDialogPalette()
            }
            .onAppear {
                guard let memory = SidePanelMemory(stored: stored) else { return }
                panel.restore(memory)
                presentedWidth = memory.width
            }
            .onChange(of: panel.memory) { stored = panel.memory.stored }
            .onChange(of: place, initial: true) {
                if let place { panel.move(to: place, hasNote: session.hasNoteForPanel && !session.showsNonNote) }
            }
            .onChange(of: panel.panelPart == nil) { presentedWidth = panel.width }
            // The path stays while a note is read, unlike the editor.
            .onChange(of: session.openNotePath) { old, new in
                panel.noteChanged(renamed: session.isRename(from: old, to: new))
            }
            // Locking keeps the path: the note is gone from the editor all the same.
            .onChange(of: session.hasNoteForPanel) { _, hasNote in if !hasNote { panel.noteChanged() } }
    }

    private var showsPanel: Binding<Bool> {
        Binding(
            get: { panel.panelPart != nil },
            // A narrowing window takes the inspector away by itself: that does not close the part.
            set: { if !$0, panel.place == .panel, place == .panel { panel.close() } })
    }

    private var shownSheet: Binding<SidePanelSheetKind?> {
        Binding(
            get: { panel.sheetPart.map(SidePanelSheetKind.init) },
            // Dismissed by the user, not because the part moved to the panel.
            set: { if $0 == nil, panel.place == .sheet, place == .sheet { panel.close() } })
    }

    /// A tap on a heading or a link: the panel stays, a sheet closes first.
    private func reveal(_ line: EditorLine) {
        perform { revealInNote(line: line, session: session, mode: mode, host: host) }
    }

    private func open(_ target: String) {
        perform {
            if let url = URL(string: target), url.scheme == "http" || url.scheme == "https" {
                openURL(url)
            } else {
                session.openLink(written: target)
            }
        }
    }

    private func perform(_ action: @escaping () -> Void) {
        guard panel.sheetPart != nil else { return action() }
        afterSheet = action
        panel.close()
    }

    private func runAfterSheet() {
        afterSheet?()
        afterSheet = nil
        onSheetDismiss()
    }
}

/// The content of the inspector: the control that chooses the part, the button that hides the panel, and the part.
private struct SidePanelColumn: View {
    let panel: SidePanelModel
    let session: VaultSession
    let agent: AgentSheetHost
    let reveal: (EditorLine) -> Void
    let openLink: (String) -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        if let colored = palette.tabletInspector {
            VStack(spacing: 0) {
                ColoredPanelTabs(panel: panel)
                WindowLine(palette: colored)
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .coloredPanel(colored, page: palette)
        } else {
            plain
        }
    }

    private var plain: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Panel", selection: Binding(get: { panel.part }, set: { panel.show($0) })) {
                    ForEach(SidePanelPart.allCases) { part in
                        Label(part.title, icon: part.symbol).tag(part)
                    }
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                Button {
                    panel.close()
                } label: {
                    AppIconView(.rightPanel)
                }
                .accessibilityLabel(Text("Hide Right Panel"))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(palette.background)
    }

    @ViewBuilder private var content: some View {
        let part = panel.part
        switch SidePanelContent.of(part, hasNote: session.hasNoteForPanel, showsNonNote: session.showsNonNote) {
        case .noNote:
            ContentUnavailableView("No note selected", icon: .note, description: Text("Pick a note in the list."))
        case .notANote:
            ContentUnavailableView(
                "Only for notes", icon: .note,
                description: Text(
                    "This card describes a note. A view, a list of tasks, an attachment or a diagram file has none."))
        case .part:
            switch part {
            case .agent: AgentSheet(model: agent.panel, settings: agent.settings, session: session, isInPanel: true)
            case .outline:
                OutlineList(session: session) { if let line = $0 { reveal(line) } }
            case .links:
                // A new list for every note: nothing of the previous one is shown while the index answers.
                LinksList(session: session) { if let line = $0 { reveal(line) } }
                    .id(session.openNotePath)
            case .properties:
                NotePropertiesForm(session: session, panel: panel, isInPanel: true) {
                    if let target = $0 { openLink(target) }
                }
            }
        }
    }
}

extension SidePanelPart {
    var title: LocalizedStringKey {
        switch self {
        case .agent: "Agent"
        case .outline: "Outline"
        case .links: "Links"
        case .properties: "Properties and Information"
        }
    }

    var symbol: AppIcon {
        switch self {
        case .agent: .agent
        case .outline: .outline
        case .links: .link
        case .properties: .info
        }
    }
}
