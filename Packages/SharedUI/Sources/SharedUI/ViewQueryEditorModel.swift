import Foundation
import Observation
import ViewsKit

/// The state of the editor of the definition of an open view (docs/09, docs/18): the text field and the visual
/// editor are two ways to change one text. The text is the source of truth. A text that is valid is applied to the
/// view at once; a change of the visual editor is written to the text (and so shown in the text field) and then
/// applied the same way. A text with something the visual editor cannot hold stays text only.
@MainActor
@Observable
public final class ViewQueryEditorModel {
    public let panel: ViewPanelModel
    /// What the text field shows.
    public private(set) var text: String
    /// What the visual editor can do with ``text``.
    public private(set) var form: ViewQueryForm
    /// Why the last change of the visual editor was refused (the text and the view stayed as they were).
    public private(set) var rejection: ViewDefinitionError?
    @ObservationIgnored private var pending: Task<Void, Never>?

    public init(panel: ViewPanelModel) {
        self.panel = panel
        let text = panel.definitionText
        self.text = text
        self.form = ViewQueryForm.analyze(text)
    }

    /// The error in the text, if it is not valid; the view keeps the last valid definition meanwhile.
    public var textError: ViewDefinitionError? {
        if case .invalid(let error) = form { return error }
        return nil
    }

    /// The definition the visual editor shows; `nil` when the text is invalid or text only.
    public var editableDefinition: ViewDefinition? {
        if case .visual(let definition) = form { return definition }
        return nil
    }

    /// Why the visual editor is off for a valid text; empty otherwise.
    public var textOnlyReasons: [TextOnlyReason] {
        if case .textOnly(_, let reasons) = form { return reasons }
        return []
    }

    /// The text field was edited. A valid text becomes the definition of the view; an invalid one only shows its
    /// error. The text and what the editors can do with it change at once (the field is bound to them while the user
    /// types); the view is evaluated afterwards, see ``settle()``.
    public func setText(_ newText: String) {
        guard newText != text else { return }
        text = newText
        rejection = nil
        form = ViewQueryForm.analyze(newText)
        switch form {
        case .visual(let definition), .textOnly(let definition, _):
            pending = Task { await apply(definition) }
        case .invalid:
            break
        }
    }

    /// Waits until the view follows the last text.
    public func settle() async {
        await pending?.value
    }

    /// A change of the visual editor. It is written to the text only when the definition it makes is valid;
    /// otherwise nothing changes and ``rejection`` says why.
    public func edit(_ change: (inout ViewDefinition) -> Void) async {
        guard case .visual(var definition) = form else { return }
        change(&definition)
        switch ViewQueryForm.commit(definition) {
        case .failure(let error):
            rejection = error
        case .success(let committed):
            rejection = nil
            guard committed != editableDefinition else { return }
            text = committed.blockText
            form = ViewQueryForm.analyze(text)
            await apply(committed)
        }
    }

    private func apply(_ definition: ViewDefinition) async {
        guard definition != panel.definition else { return }
        await panel.setDefinition(text: definition.blockText)
    }
}
