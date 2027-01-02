import SharedUI
import SwiftUI
import ThemeKit

/// Settings › Appearance › Bottom Bar of the iPhone (docs/09): which places are in the bar and in which order. One
/// list with two parts, so that a row can be dragged from one to the other.
struct BottomBarSettingsPage: View {
    @AppStorage(PhoneBarChoice.storageKey) private var stored = ""
    @Environment(\.themePalette) private var palette
    /// A refused drag leaves the list as dragged: a new list shows the stored order again.
    @State private var refused = 0

    private var choice: PhoneBarChoice { PhoneBarChoice(stored: stored) }

    var body: some View {
        CardForm {
            Section {
                ForEach(choice.rows, id: \.self) { row in
                    switch row {
                    case .place(let place): self.row(place)
                    case .menuHeading:
                        Text("Not in the Bar").font(.headline).foregroundStyle(palette.muted)
                            .moveDisabled(true).accessibilityAddTraits(.isHeader)
                    }
                }
                .onMove { source, destination in
                    guard let first = source.first else { return }
                    if !change({ $0.moveRow(from: first, to: destination) }) { refused += 1 }
                }
            } header: {
                Text("In the Bar")
            } footer: {
                Text(
                    """
                    Drag the places. The bar holds at most five and More, and Notes stays in it. \
                    Home shows only with a home page, Today only with daily notes.
                    """)
            }
        }
        .id(refused)
        .environment(\.editMode, .constant(.active))
        .settingsPage("Bottom Bar")
    }

    private func row(_ place: AppPlace) -> some View {
        HStack(spacing: 10) {
            AppIconView(place.icon).foregroundStyle(palette.accentText).iconColumn().accessibilityHidden(true)
            Text(place.title)
        }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            if can({ $0.move(place, up: true) }) {
                Button("Move Up") { change { $0.move(place, up: true) } }
            }
            if can({ $0.move(place, up: false) }) {
                Button("Move Down") { change { $0.move(place, up: false) } }
            }
            if can({ $0.setInBar(place, false) }) {
                Button("Remove from Bar") { change { $0.setInBar(place, false) } }
            }
            if can({ $0.setInBar(place, true) }) {
                Button("Move to Bar") { change { $0.setInBar(place, true) } }
            }
        }
    }

    private func can(_ step: (inout PhoneBarChoice) -> Bool) -> Bool {
        var copy = choice
        return step(&copy)
    }

    @discardableResult
    private func change(_ step: (inout PhoneBarChoice) -> Bool) -> Bool {
        var new = choice
        guard step(&new) else { return false }
        stored = new.stored
        return true
    }
}
