import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// The bar above an open view (docs/09, docs/18), as high and as plain as the bar of a note: a button for the filter,
/// the sorting, the grouping and the properties of the view, each with a popover of the controls, and what it is set to
/// on the button. When they do not fit, the buttons are icons only (#1566). On the right: the advanced text of the
/// definition, a new view, the state of saving and Save. In the narrowest bar the advanced text and Save As… are in a
/// menu (#1579).
struct ViewBarView: View {
    static let height: CGFloat = NoteBarView.height

    let session: VaultSession
    let model: ViewPanelModel
    let query: ViewQueryEditorModel
    @Binding var showsAdvanced: Bool
    @Binding var saving: Bool
    @Environment(\.chrome) private var chrome
    @State private var open: ViewBarSection?

    var body: some View {
        LevelRow(levels: ViewBarDetail.allCases.count) { level, isMeasured in
            row(ViewBarDetail.allCases[level], isMeasured: isMeasured)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .background(chrome.background)
        .accessibilityElement(children: .contain)
    }

    private func row(_ detail: ViewBarDetail, isMeasured: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(ViewBar.sections(for: model.definition.layout)) { section in
                SectionButton(
                    query: query, section: section, showsTitle: detail.showsTitles,
                    open: isMeasured ? .constant(nil) : $open
                )
                .fixedSize()
            }
            Spacer(minLength: 8)
            if detail.showsActions {
                Button {
                    showsAdvanced.toggle()
                } label: {
                    Label("Advanced", icon: showsAdvanced ? .chevronDown : .chevronRight)
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(AppButtonStyle(showsAdvanced ? .selected : .text, palette: chrome))
                .fixedSize()
                .help("The text of the definition of the view")
            }
            NewViewMenu(session: session)
            if detail.showsState, let state = model.saveState.label {
                Text(state)
                    .chromeFont(11)
                    .fixedSize()
                    .foregroundStyle(chrome.segments.label)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(chrome.segments.track, in: Capsule())
            }
            // VoiceOver reads the state on the first of the buttons when the bar has no room to show it.
            saveButtons(detail)
            if !detail.showsActions { actionsMenu }
        }
    }

    /// What the narrowest bar has no room for. A view without a name keeps its button Save View… in the bar.
    private var actionsMenu: some View {
        Menu {
            Toggle("Advanced", isOn: $showsAdvanced)
            if model.name != nil {
                Divider()
                Button("Save As…") { saving = true }.disabled(!model.canSave)
            }
        } label: {
            AppIconView(.more, size: 13)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(AppButtonStyle(showsAdvanced ? .selected : .text, palette: chrome))
        .fixedSize()
        .help("View Actions")
        .accessibilityLabel(Text("View Actions"))
    }

    @ViewBuilder private func saveButtons(_ detail: ViewBarDetail) -> some View {
        let isSaved = model.name != nil
        let hiddenState = detail.showsState ? "" : model.saveState.label ?? ""
        if model.name != nil, model.hasUnsavedChanges {
            Button("Save") {
                do {
                    try session.saveOpenView(as: model.name ?? "")
                } catch {
                    model.report(error)
                }
            }
            .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            .fixedSize()
            .disabled(!model.canSave)
            .help(model.canSave ? Text("Save the changes of the view") : Text("The text of the view is not valid."))
            .accessibilityValue(Text(hiddenState))
        }
        if detail.showsActions || !isSaved {
            Button(model.name == nil ? "Save View…" : "Save As…") { saving = true }
                .buttonStyle(AppButtonStyle(model.name == nil ? .primary : .secondary, palette: chrome))
                .fixedSize(horizontal: detail.showsActions, vertical: false)
                .disabled(!model.canSave)
                .accessibilityValue(Text(isSaved ? "" : hiddenState))
        }
    }
}

/// One button of the bar: its title, what it is set to, and the popover of its controls.
private struct SectionButton: View {
    let query: ViewQueryEditorModel
    let section: ViewBarSection
    let showsTitle: Bool
    @Binding var open: ViewBarSection?
    @Environment(\.chrome) private var chrome

    private var activity: ViewBarActivity {
        ViewBar.activity(of: section, in: query.shownDefinition)
    }

    private var isOpen: Binding<Bool> {
        Binding(get: { open == section }, set: { if $0 { open = section } else if open == section { open = nil } })
    }

    var body: some View {
        let activity = activity
        Button {
            isOpen.wrappedValue.toggle()
        } label: {
            HStack(spacing: 5) {
                AppIconView(section.symbol, size: 12)
                    .foregroundStyle(chrome.muted)
                    .accessibilityHidden(true)
                if showsTitle {
                    Text(section.title)
                    switch activity {
                    case .none: EmptyView()
                    case .count(let count): Text(verbatim: CountText.number(count)).monospacedDigit()
                    case .text(let text): WidthLimit(140) { Text(text).lineLimit(1) }
                    }
                }
            }
        }
        .buttonStyle(AppButtonStyle(activity == .none && open != section ? .text : .selected, palette: chrome))
        .help(showsTitle ? "" : ViewBar.tooltip(of: section, activity: activity))
        .accessibilityLabel(Text(section.title))
        .accessibilityValue(Text(activity.spoken ?? ""))
        .popover(isPresented: isOpen, arrowEdge: .bottom) {
            ScrollView { ViewQuerySection(query: query, section: section) }
                .frame(maxHeight: 380)
                .fixedSize(horizontal: false, vertical: true)
                .solidPopover()
        }
    }
}
