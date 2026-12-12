import Foundation
import Observation
import ViewsKit

/// The state of the editor of the definition of an open view (docs/09, docs/18): the text field and the visual
/// controls are two ways to change one text. The text is the source of truth and lives in
/// ``ViewPanelModel/sourceText``, so it survives closing the editor. A valid text is applied to the view after a
/// short pause in typing; a change of the controls is written to the text (and so shown in the text field) and
/// applied at once. The controls work only on a text written the way the editor writes it; for another writing the
/// user converts it first (``convertToEditorForm()``), and a text with something the controls cannot hold stays text
/// only.
@MainActor
@Observable
public final class ViewQueryEditorModel {
    public let panel: ViewPanelModel
    /// What the text field shows.
    public private(set) var text: String
    /// What the controls can do with ``text``.
    public private(set) var form: ViewQueryForm
    /// Why the last change of the controls was refused (the text and the view stayed as they were).
    public private(set) var rejection: ViewDefinitionError?
    /// A change of the controls that was refused for a reason other than the definition it would make.
    public private(set) var notice: Notice?

    public enum Notice: Sendable, Hashable {
        /// A column name with a `:` would read as a column with a type.
        case columnNameHasColon
    }

    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private let pause: Duration
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void

    /// - Parameters:
    ///   - pause: how long typing has to stop before the text is applied to the view.
    ///   - sleep: waits for it; tests replace it.
    public init(
        panel: ViewPanelModel, pause: Duration = .milliseconds(300),
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.panel = panel
        self.pause = pause
        self.sleep = sleep
        let text = panel.sourceText
        self.text = text
        self.form = ViewQueryForm.analyze(text)
    }

    /// The error in the text, if it is not valid; the view keeps the last valid definition meanwhile.
    public var textError: ViewDefinitionError? {
        if case .invalid(let error) = form { return error }
        return nil
    }

    /// The definition the controls change; `nil` unless the text is written the way the editor writes it.
    public var editableDefinition: ViewDefinition? {
        if case .visual(let definition) = form { return definition }
        return nil
    }

    /// The definition the controls show (disabled when it cannot be edited): the one of the text, or the last valid.
    public var shownDefinition: ViewDefinition {
        switch form {
        case .visual(let definition), .otherWriting(let definition), .textOnly(let definition, _): definition
        case .invalid: panel.definition
        }
    }

    /// Whether the text is valid and held by the controls, but written another way than the editor writes it.
    public var canConvert: Bool {
        if case .otherWriting = form { return true }
        return false
    }

    /// Why the controls are off for a valid text that has something they cannot hold; empty otherwise.
    public var textOnlyReasons: [TextOnlyReason] {
        if case .textOnly(_, let reasons) = form { return reasons }
        return []
    }

    /// The text field was edited. The text and what the controls can do with it change at once; a valid text is
    /// applied to the view after a pause in typing (a newer text replaces the one that waits), see ``settle()``.
    public func setText(_ newText: String) {
        guard newText != text else { return }
        pending?.cancel()
        setSource(newText)
        rejection = nil
        notice = nil
        switch form {
        case .visual(let definition), .otherWriting(let definition), .textOnly(let definition, _):
            let (pause, sleep) = (pause, sleep)
            pending = Task {
                await sleep(pause)
                guard !Task.isCancelled else { return }
                await apply(definition)
            }
        case .invalid:
            break
        }
    }

    /// Waits until the view follows the last text.
    public func settle() async {
        await pending?.value
    }

    /// Writes the text the way the editor writes it, so that the controls can work on it. It means the same.
    public func convertToEditorForm() async {
        guard case .otherWriting(let definition) = form else { return }
        pending?.cancel()
        setSource(definition.blockText)
        rejection = nil
        notice = nil
        await apply(definition)
    }

    /// A change of the controls. It is written to the text only when the definition it makes is valid; otherwise
    /// nothing changes and ``rejection`` says why.
    /// - Returns: whether the change was accepted (also when it changes nothing).
    @discardableResult
    public func edit(_ change: (inout ViewDefinition) -> Void) async -> Bool {
        guard case .visual(var definition) = form else { return false }
        change(&definition)
        notice = nil
        switch ViewQueryForm.commit(definition) {
        case .failure(let error):
            rejection = error
            return false
        case .success(let committed):
            rejection = nil
            guard committed != editableDefinition else { return true }
            pending?.cancel()
            setSource(committed.blockText)
            await apply(committed)
            return true
        }
    }

    /// Adds a column to the table. A name with `:` would be read as a column with a type, which the controls do not
    /// set, so it is refused with a ``notice``.
    @discardableResult
    public func addColumn(named name: String) async -> Bool {
        guard !name.contains(":") else {
            notice = .columnNameHasColon
            return false
        }
        return await edit { definition in
            guard case .table(var layout) = definition.layout, !layout.columns.contains(where: { $0.name == name })
            else { return }
            layout.columns.append(ViewColumn(name: name))
            definition.layout = .table(layout)
        }
    }

    private func setSource(_ newText: String) {
        text = newText
        panel.sourceText = newText
        form = ViewQueryForm.analyze(newText)
    }

    private func apply(_ definition: ViewDefinition) async {
        guard definition != panel.definition else { return }
        await panel.setDefinition(text: definition.blockText)
    }
}
