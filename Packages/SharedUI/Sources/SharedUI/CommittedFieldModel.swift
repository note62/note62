import Observation

/// The state of a small text field of an editor that applies its text when Return is pressed or the field loses
/// focus (not on every key: a half typed name would be refused on the way). The field shows what the user types;
/// when the change is refused it shows the value the model has again.
@MainActor
@Observable
public final class CommittedFieldModel {
    /// What the field shows.
    public var draft = ""
    /// The value the model has, as the field of the view shows it.
    public private(set) var value = ""

    public init() {}

    /// The model has a new value (also the first one): the field shows it.
    public func valueChanged(_ newValue: String) {
        value = newValue
        draft = newValue
    }

    /// The text a commit is running for, so that Return and the loss of focus together do not apply it twice.
    private var inFlight: String?

    /// Applies the draft. `commit` returns whether the change was accepted. The draft goes back to the value the
    /// model has when the change was refused (unless `keepsRefused`: a field that adds something keeps what was
    /// typed so the user can correct it), and when it was accepted shows the value of the moment the answer comes,
    /// not of the moment the commit began (a new value can arrive meanwhile, and a value that is written
    /// differently, `" x "` is `x`, is shown as the model has it). A draft the user went on typing in is left alone.
    public func commit(keepsRefused: Bool = false, _ commit: (String) async -> Bool) async {
        let text = draft
        guard text != value, text != inFlight else { return }
        inFlight = text
        let accepted = await commit(text)
        inFlight = nil
        guard draft == text else { return }
        if accepted || !keepsRefused { draft = value }
    }
}
