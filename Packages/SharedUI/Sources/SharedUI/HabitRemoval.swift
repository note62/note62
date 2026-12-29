import Foundation
import SwiftUI
import TasksKit

/// The question asked before a day of a habit is removed (#1433): the line of the day may carry a text.
public struct HabitRemoval: Sendable, Equatable {
    public let path: String
    public let name: String
    public let day: TaskDate
    /// What follows the date on every line of the day, as it was when the question was asked.
    let notes: [String]

    /// The text that will be deleted, empty when the lines carry none.
    public var text: String { notes.filter { !$0.isEmpty }.joined(separator: "\n") }
}

extension View {
    /// Asks before the day of `removal` is removed; Cancel changes nothing.
    public func habitRemovalAlert(_ removal: Binding<HabitRemoval?>, session: VaultSession) -> some View {
        modifier(HabitRemovalAlert(removal: removal, session: session))
    }
}

private struct HabitRemovalAlert: ViewModifier {
    @Binding var removal: HabitRemoval?
    let session: VaultSession
    @Environment(\.locale) private var locale

    func body(content: Content) -> some View {
        content.alert(
            title,
            isPresented: Binding(
                get: { removal != nil },
                set: { if !$0 { removal = nil } }),
            presenting: removal
        ) { asked in
            Button("Remove Entry", role: .destructive) { session.removeHabitDay(asked) }
            Button("Cancel", role: .cancel) {}
        } message: { asked in
            if !asked.text.isEmpty { Text("This text will be deleted:\n\(asked.text)") }
        }
    }

    private var title: Text {
        guard let removal else { return Text(verbatim: "") }
        let date = HabitDetailText.date(removal.day, .dateTime.day().month(.wide).year(), locale: locale)
        return Text("Remove the entry of “\(removal.name)” for \(date)?")
    }
}
