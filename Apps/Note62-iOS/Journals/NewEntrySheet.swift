import SharedUI
import SwiftUI
import VaultKit

/// **New Entry** of a journal (ADR 0015): an empty field, what the user picked in the suggestions and, when the journal
/// records it, the place. Nothing is written into the vault before Done.
struct NewEntrySheet: View {
    let session: VaultSession
    @Bindable var draft: JournalEntryDraft
    @State private var picksSuggestion = false
    @State private var asksToDiscard = false
    @FocusState private var textFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette

    /// The journal is protected and closed: what is written here may not stay on screen.
    private var isClosed: Bool { session.isInLockedFolder(draft.journal) && !session.canRead(draft.journal) }

    var body: some View {
        NavigationStack {
            Form {
                text
                if !draft.otherJournals.isEmpty { otherJournals }
                if draft.offersSuggestions, JournalSuggestions.isAvailable { suggestions }
                if draft.recordsPlace {
                    Section("Place") {
                        TextField("Place", text: Binding(get: { draft.place }, set: { draft.writePlace($0) }))
                    }
                }
                Section {
                    DatePicker("Date", selection: day, in: ...Date.now, displayedComponents: .date)
                }
            }
            .disabled(draft.isWorking)
            .flatForm()
            .navigationTitle(Text(verbatim: JournalText.day(draft.date, today: JournalDate(.now), locale: locale)))
            .flatBar()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                FlatToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) {
                        if draft.hasContent { asksToDiscard = true } else { discard() }
                    }
                    .disabled(draft.isWorking)
                    .confirmationDialog("Discard the entry?", isPresented: $asksToDiscard, titleVisibility: .visible) {
                        Button("Discard", role: .destructive, action: discard)
                    }
                }
                FlatToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: finish).disabled(!draft.canFinish)
                }
            }
        }
        .flatSheet()
        .interactiveDismissDisabled(draft.hasContent || draft.isWorking)
        .journalSuggestions(isPresented: $picksSuggestion) { draft.add($0) }
        .task { await draft.load() }
        // Ends when the place is written or picked meanwhile.
        .task(id: draft.wantsCurrentPlace) {
            guard draft.wantsCurrentPlace, let name = await CurrentPlace.name(locale: locale) else { return }
            draft.offerCurrentPlace(name)
        }
        .onAppear { textFocused = true }
        .onChange(of: isClosed) {
            guard isClosed else { return }
            write { await draft.journalClosed() }
        }
    }

    private var text: some View {
        Section {
            TextField("What do you want to remember about this day?", text: $draft.text, axis: .vertical)
                .lineLimit(5...)
                .focused($textFocused)
        } footer: {
            if let notice = draft.notice {
                Label(JournalText.message(notice), icon: .alert).foregroundStyle(palette.danger)
            }
        }
    }

    /// The journal is not there any more: where the entry goes instead.
    private var otherJournals: some View {
        Section {
            ForEach(draft.otherJournals) { journal in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: journal.name)
                        Text(journal.isProtected ? "Protected with a password" : "Not protected")
                            .font(.footnote)
                            .foregroundStyle(palette.muted)
                    }
                    Spacer(minLength: 4)
                    ActionButton(title: "Save Here") { finish(in: journal) }
                        .accessibilityLabel(Text("Save in “\(journal.name)”"))
                }
            }
        } header: {
            Text("Save in Another Journal")
        }
    }

    private var suggestions: some View {
        Section {
            ForEach(draft.picks) { pick in
                HStack(spacing: 8) {
                    PickContent(content: pick.content)
                    Spacer(minLength: 4)
                    Button {
                        draft.remove(pick.id)
                    } label: {
                        AppIconView(.close).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.muted)
                    .accessibilityLabel(Text("Remove"))
                }
            }
            ActionButton(title: "Suggestions…") { picksSuggestion = true }
        } footer: {
            Text("Only what you pick is added.")
        }
    }

    private var day: Binding<Date> {
        Binding(
            get: {
                let day = DateComponents(year: draft.date.year, month: draft.date.month, day: draft.date.day)
                return Calendar(identifier: .gregorian).date(from: day) ?? .now
            },
            set: { if let day = JournalDate($0) { draft.date = day } })
    }

    private func finish() {
        write { await draft.finish() != nil }
    }

    private func finish(in journal: Journal) {
        write { await draft.finish(in: journal.path) != nil }
    }

    /// The app may be on its way to the background: the system waits until the entry is written.
    private func write(_ save: @escaping @MainActor () async -> Bool) {
        let time = SuspensionDelay()
        Task {
            if await save() { dismiss() }
            time.end()
        }
    }

    private func discard() {
        Task {
            await draft.discard()
            dismiss()
        }
    }
}

/// A picked photo in small, or a picked text.
private struct PickContent: View {
    let content: JournalEntryDraft.Pick.Content
    @State private var thumbnail: UIImage?

    var body: some View {
        switch content {
        case .text(let text): Text(verbatim: text)
        case .photo(let photo):
            ZStack {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else {
                    Color.clear
                }
            }
            .frame(width: 92, height: 62)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .accessibilityElement()
            .accessibilityLabel(Text("Photo"))
            .task {
                thumbnail = await UIImage(data: photo.data)?
                    .byPreparingThumbnail(ofSize: CGSize(width: 400, height: 400))
            }
        }
    }
}
