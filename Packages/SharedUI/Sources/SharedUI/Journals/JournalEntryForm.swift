#if os(macOS)
import IconKit
import IconKitUI
import SwiftUI
import ThemeKit
import VaultKit

/// The date picker of the app in a popover: it starts at the day and gives the chosen one.
public typealias JournalDayPicker = (JournalDate, @escaping (JournalDate) -> Void) -> AnyView

/// The field of New Entry in the page of a journal (ADR 0015, docs/09): the day, which can be changed, the text and
/// the photos. Nothing is in the vault until Done, a photo or another page.
struct JournalEntryForm: View {
    let session: VaultSession
    @Bindable var draft: NewJournalEntryModel
    /// Asks for the photos.
    let choosePhotos: () -> Void
    let dayPicker: JournalDayPicker
    /// The journal records the place (``JournalSettings/recordPlace``).
    var recordsPlace = false
    @State private var picksDay = false
    @State private var asksToDiscard = false
    @FocusState private var isFocused: Bool
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: JournalText.heading(draft.date))
                    .font(palette.font(18, .semibold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                // The day is in the name of the note once it is made.
                if draft.path == nil {
                    Button("Change Day…") { picksDay = true }
                        .buttonStyle(AppButtonStyle(.text, palette: palette))
                        .popover(isPresented: $picksDay) {
                            dayPicker(draft.date) {
                                draft.date = $0
                                picksDay = false
                            }
                        }
                }
                Spacer(minLength: 8)
                Button("Cancel", role: .cancel) {
                    if draft.hasText { asksToDiscard = true } else { discard() }
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(AppButtonStyle(.secondary, palette: palette))
                Button("Done") { Task { await session.finishJournalDraft(draft) } }
                    // Return is a new line of the text.
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(AppButtonStyle(.primary, palette: palette))
            }
            field
            if recordsPlace { place }
            if let error = draft.error {
                Label(JournalText.message(error), icon: .alert)
                    .font(palette.font(12))
                    .foregroundStyle(palette.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: choosePhotos) { Label("Add Photos…", icon: .photo) }
                .buttonStyle(AppButtonStyle(.secondary, palette: palette))
        }
        .disabled(draft.isSaving)
        .onAppear { isFocused = true }
        .confirmationDialog("Discard this entry?", isPresented: $asksToDiscard) {
            Button("Discard Text", role: .destructive, action: discard)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("What you have written is not saved yet.")
        }
    }

    private func discard() { Task { await session.discardJournalDraft(draft) } }

    /// Typed by hand; the Mac offers none.
    private var place: some View {
        TextField("Place", text: $draft.place)
            .textFieldStyle(.plain)
            .font(palette.font(13))
            .foregroundStyle(palette.text)
            .padding(.horizontal, 7)
            .frame(maxWidth: 320, minHeight: AppButtonStyle.height)
            .overlay(RoundedRectangle(cornerRadius: AppButtonStyle.radius).strokeBorder(palette.border))
    }

    private var field: some View {
        TextEditor(text: $draft.text)
            .font(palette.font(14))
            .foregroundStyle(palette.text)
            .scrollContentBackground(.hidden)
            .focused($isFocused)
            .accessibilityLabel(Text("Text of the entry"))
            .overlay(alignment: .topLeading) {
                if draft.text.isEmpty {
                    Text("What do you want to remember about this day?")
                        .font(palette.font(14))
                        .foregroundStyle(palette.muted)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 320)
            .overlay(RoundedRectangle(cornerRadius: AppButtonStyle.radius).strokeBorder(palette.border))
    }
}
#endif
