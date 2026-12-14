import SharedUI
import SwiftUI
import TasksKit
import ThemeKit

/// The bar above an open view (docs/09, docs/18), as high and as plain as the bar of a note: a button for the filter,
/// the sorting, the grouping and the properties of the view, each with a popover of the controls, and what it is set to
/// on the button. On the right: the advanced text of the definition, a new view, the state of saving and Save.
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
        HStack(spacing: 6) {
            ForEach(ViewBar.sections(for: model.definition.layout)) { section in
                SectionButton(query: query, section: section, open: $open)
            }
            Spacer(minLength: 8)
            Button {
                showsAdvanced.toggle()
            } label: {
                Label("Advanced", systemImage: showsAdvanced ? "chevron.down" : "chevron.right")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(AppButtonStyle(showsAdvanced ? .selected : .text, palette: chrome))
            .help("The text of the definition of the view")
            NewViewMenu(session: session)
            if let state = model.saveState.label {
                Text(state)
                    .chromeFont(11)
                    .foregroundStyle(chrome.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(chrome.control, in: Capsule())
            }
            saveButtons
        }
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .background(chrome.background)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var saveButtons: some View {
        if model.name != nil, model.hasUnsavedChanges {
            Button("Save") {
                do {
                    try session.saveOpenView(as: model.name ?? "")
                } catch {
                    model.report(error)
                }
            }
            .buttonStyle(AppButtonStyle(.primary, palette: chrome))
            .disabled(!model.canSave)
            .help(model.canSave ? Text("Save the changes of the view") : Text("The text of the view is not valid."))
        }
        Button(model.name == nil ? "Save View…" : "Save As…") { saving = true }
            .buttonStyle(AppButtonStyle(model.name == nil ? .primary : .secondary, palette: chrome))
            .disabled(!model.canSave)
    }
}

/// One button of the bar: its title, what it is set to, and the popover of its controls.
private struct SectionButton: View {
    let query: ViewQueryEditorModel
    let section: ViewBarSection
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
                Image(systemName: section.symbol)
                    .font(.system(size: 11))
                    .foregroundStyle(chrome.muted)
                    .accessibilityHidden(true)
                Text(section.title)
                switch activity {
                case .none: EmptyView()
                case .count(let count): Text(verbatim: CountText.number(count)).monospacedDigit()
                case .text(let text): Text(text).lineLimit(1).frame(maxWidth: 140)
                }
            }
        }
        .buttonStyle(AppButtonStyle(activity == .none && open != section ? .text : .selected, palette: chrome))
        .accessibilityValue(Text(activity.spoken ?? ""))
        .popover(isPresented: isOpen, arrowEdge: .bottom) {
            ScrollView { ViewQuerySection(query: query, section: section) }
                .frame(maxHeight: 380)
                .fixedSize(horizontal: false, vertical: true)
                .solidPopover()
        }
    }
}
