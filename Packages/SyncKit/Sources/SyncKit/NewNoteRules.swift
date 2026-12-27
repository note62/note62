/// What the engine cannot know about a note and the app hands over, so that a note created on two devices does not
/// end as a conflict when only one result makes sense (docs/06, "A note created on two devices").
public struct NewNoteRules: Sendable {
    /// The stable ID of the note, `nil` when it has none.
    public var id: @Sendable (_ text: String) -> String?
    /// The text with its ID replaced by a fixed one: equal for two versions that differ only in the ID.
    public var withoutID: @Sendable (_ text: String) -> String
    /// `text` with the value of its ID replaced by the one of `other`, every other byte as it is; `nil` when either
    /// has no ID written in a form that can be taken over.
    public var withIDOf: @Sendable (_ text: String, _ other: String) -> String?
    /// The note at `path` is still as the app created it (apart from the ID). `false` whenever that is not certain.
    public var isUntouched: @Sendable (_ path: String, _ text: String) async -> Bool
    /// A link in the vault, outside the note at `path`, uses `id`.
    public var isLinked: @Sendable (_ path: String, _ id: String) async -> Bool

    public init(
        id: @escaping @Sendable (String) -> String?, withoutID: @escaping @Sendable (String) -> String,
        withIDOf: @escaping @Sendable (String, String) -> String?,
        isUntouched: @escaping @Sendable (String, String) async -> Bool,
        isLinked: @escaping @Sendable (String, String) async -> Bool
    ) {
        self.id = id
        self.withoutID = withoutID
        self.withIDOf = withIDOf
        self.isUntouched = isUntouched
        self.isLinked = isLinked
    }
}
