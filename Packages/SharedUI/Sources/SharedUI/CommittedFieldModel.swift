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

    /// Applies the draft. `commit` returns whether the change was accepted. The draft goes back to the value the
    /// model has when the change was refused, and also when it was accepted but the value is written differently
    /// (`" x "` is `x`) or did not change; it is the value of the moment the answer comes, not of the moment the
    /// commit began (a new value can arrive meanwhile). A draft the user went on typing in is left alone.
    public func commit(_ commit: (String) async -> Bool) async {
        let text = draft
        guard text != value else { return }
        let accepted = await commit(text)
        guard draft == text else { return }
        if !accepted || draft != value { draft = value }
    }
}
