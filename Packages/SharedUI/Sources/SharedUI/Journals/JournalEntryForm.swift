#if os(macOS)
import IconKit
import IconKitUI
import SwiftUI
import ThemeKit
import VaultKit

/// The date picker of the app in a popover: it starts at the day and gives the chosen one.
public typealias JournalDayPicker = (JournalDate, @escaping (JournalDate) -> Void) -> AnyView

/// The field of New Entry in the page of a journal (ADR 0015, docs/09): the day, which can be changed, the text and
/// the photos. Nothing is in the vault until Done or another page.
struct JournalEntryForm: View {
    let session: VaultSession
    @Bindable var draft: JournalEntryDraft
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
                Button("Change Day…") { picksDay = true }
                    .buttonStyle(AppButtonStyle(.text, palette: palette))
                    .popover(isPresented: $picksDay) {
                        dayPicker(draft.date) {
                            draft.date = $0
                            picksDay = false
                        }
                    }
                Spacer(minLength: 8)
                Button("Cancel", role: .cancel) {
                    if draft.isUnwritten { asksToDiscard = true } else { discard() }
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(AppButtonStyle(.secondary, palette: palette))
                Button("Done") { Task { await session.finishJournalDraft(draft) } }
                    // Return is a new line of the text.
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(AppButtonStyle(.primary, palette: palette))
            }
            field
            if !draft.picks.isEmpty { photos }
            if recordsPlace { place }
            if let notice = draft.notice {
                Label(JournalText.message(notice), icon: .alert)
                    .font(palette.font(12))
                    .foregroundStyle(palette.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(action: choosePhotos) { Label("Add Photos…", icon: .photo) }
                .buttonStyle(AppButtonStyle(.secondary, palette: palette))
        }
        .disabled(draft.isWorking)
        .onAppear { isFocused = true }
        .confirmationDialog("Discard this entry?", isPresented: $asksToDiscard) {
            Button("Discard", role: .destructive, action: discard)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("What you have written and the photos are not saved yet.")
        }
    }

    private func discard() { Task { await session.discardJournalDraft(draft) } }

    private var photos: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(draft.picks) { pick in
                if let photo = pick.content.photo {
                    PhotoTile(name: photo.fileName ?? "", preview: pick.preview) { draft.remove(pick.id) }
                }
            }
        }
    }

    /// Typed by hand; the Mac offers none.
    private var place: some View {
        TextField("Place", text: Binding(get: { draft.place }, set: { draft.writePlace($0) }))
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

/// A chosen photo in small; its name and the button that takes it out of the entry again are under it.
private struct PhotoTile: View {
    let name: String
    let preview: CGImage?
    let remove: () -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(spacing: 4) {
            // The picture fills its frame, so it says nothing about the size of the tile.
            palette.accentSoft
                .frame(height: 72)
                .overlay {
                    if let preview {
                        Image(decorative: preview, scale: 1).resizable().scaledToFill()
                    } else {
                        AppIconView(.photo).foregroundStyle(palette.muted)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: AppButtonStyle.radius, style: .continuous))
            HStack(spacing: 4) {
                Text(verbatim: name)
                    .font(palette.font(11))
                    .foregroundStyle(palette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(Text(verbatim: name))
                Spacer(minLength: 0)
                Button(action: remove) {
                    AppIconView(.close, size: 10).frame(width: 16, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.muted)
                .help(Text("Remove \(name)"))
                .accessibilityLabel(Text("Remove \(name)"))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: name))
    }
}
#endif
