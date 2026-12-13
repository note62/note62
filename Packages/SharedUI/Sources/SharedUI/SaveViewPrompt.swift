import Foundation

/// What the window "Save View" has decided about replacing: a name that is taken is replaced only after the user
/// was asked and pressed "Replace", and only under that name. Another name is a new question (the answer to one
/// name must not replace a different view).
public struct SaveViewPrompt: Equatable, Sendable {
    /// The name the user was told is taken (and so the one "Replace" is for).
    public private(set) var confirmedName: String?

    public init(confirmed: String? = nil) {
        confirmedName = confirmed.map(Self.normalized)
    }

    /// `replacing` of ``VaultSession/saveOpenView(as:replacing:)`` for the name typed.
    public func replacing(_ typed: String) -> Bool {
        confirmedName == Self.normalized(typed)
    }

    /// The save was refused because the name is taken.
    public mutating func nameIsTaken(_ typed: String) {
        confirmedName = Self.normalized(typed)
    }

    /// The name was typed again: the answer holds only for the name it was given for.
    public mutating func nameEdited(to typed: String) {
        if confirmedName != Self.normalized(typed) { confirmedName = nil }
    }

    private static func normalized(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespaces).precomposedStringWithCanonicalMapping
    }
}
