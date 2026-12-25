import AppKit
import SharedUI
import SwiftUI

/// The field that replaces a name while it is being renamed (docs/09): Return renames, Esc cancels and a click
/// elsewhere renames too, as in the Finder.
struct InlineNameField: View {
    @Bindable var model: RefactorModel
    let actions: ItemActions
    /// Return or Esc closed the field: the list takes the keyboard back.
    var finishedByKey: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        TextField("New name", text: $model.name)
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .focused($focused)
            .onAppear { focused = true }
            .onSubmit {
                finish {
                    let pending = await actions.inline.commit()
                    if actions.inline.editing == nil { finishedByKey() }
                    return pending
                }
            }
            .onExitCommand {
                actions.inline.cancel()
                finishedByKey()
            }
            .onChange(of: focused) { had, has in if had && !has { leave() } }
            .onDisappear { leave() }
    }

    private func leave() {
        finish { await actions.inline.focusLost(of: model) }
    }

    private func finish(_ rename: @escaping @MainActor () async -> RefactorModel?) {
        Task { if let pending = await rename() { actions.showRename(pending) } }
    }
}

extension NSEvent.ModifierFlags {
    /// ⌘ and ⇧ build a selection; a click with them never renames.
    var extendsSelection: Bool { !isDisjoint(with: [.command, .shift]) }
}

extension NSEvent? {
    /// The number of clicks of the event when it ends a click; other events (the accessibility action comes with a
    /// key press) count as one.
    var clickCountOfMouseUp: Int {
        guard let self, self.type == .leftMouseUp else { return 1 }
        return self.clickCount
    }
}
