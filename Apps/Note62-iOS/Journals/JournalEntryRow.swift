import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

/// An entry in the timeline: the day beside the first entry of it, then the place, the text and the photos. The entry
/// is read only while its row is on screen.
struct EntryRow: View {
    /// One row of photos; the iPhone has no room for more.
    static var pictureLimit: Int { UIDevice.current.userInterfaceIdiom == .pad ? 4 : 3 }

    let model: JournalTimelineModel
    let entry: JournalEntry
    let showsDay: Bool
    let isProtected: Bool
    let open: () -> Void
    @ScaledMetric(relativeTo: .title3) private var dayWidth = 44
    @Environment(\.locale) private var locale
    @Environment(\.themePalette) private var palette

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 2) {
                    if showsDay {
                        Text(entry.date.day, format: .number).font(.title3.bold()).foregroundStyle(palette.text)
                        Text(verbatim: JournalText.month(entry.date, today: model.today, locale: locale))
                            .font(.caption)
                            .foregroundStyle(palette.muted)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(width: dayWidth)
                EntryContent(state: model.cards[entry.path], title: title)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 12)
            .frame(minHeight: 44)
            .overlay(alignment: .top) { if showsDay { ThinDivider(palette: palette) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.text)
        // The day is said with every entry, also where it is not written.
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(Text(verbatim: JournalText.title(of: entry, locale: locale)))
        .accessibilityValue(value)
        .accessibilityAction(.default, open)
        .onAppear { model.show(entry) }
        .onDisappear { model.hide(entry) }
    }

    /// A title in the name of the file, which only a readable journal has.
    private var title: String? {
        guard !isProtected, entry.name.number == nil else { return nil }
        let title = (entry.name.fileName as NSString).deletingPathExtension.dropFirst(11)
        return title.isEmpty ? nil : String(title)
    }

    private var value: Text {
        guard let card = model.cards[entry.path]?.card else { return Text(verbatim: "") }
        let words = Text(verbatim: [card.place, card.text].compactMap { $0 }.joined(separator: ", "))
        return card.pictures.isEmpty ? words : Text("\(words), \(Text("\(card.pictures.count) photos"))")
    }
}

/// The place, the text and the photos of an entry, or why there are none.
private struct EntryContent: View {
    let state: JournalCardState?
    let title: String?
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title { Text(verbatim: title).fontWeight(.semibold) }
            switch state {
            // Keeps the height of a line while the entry is read.
            case nil: Text(verbatim: " ")
            case .locked: Text("This entry is locked.").foregroundStyle(palette.muted)
            case .failed: Text("This entry cannot be read.").foregroundStyle(palette.muted)
            case .card(let card): self.card(card)
            }
        }
    }

    @ViewBuilder private func card(_ card: JournalCard) -> some View {
        if let place = card.place {
            Text(verbatim: place).font(.footnote).foregroundStyle(palette.muted)
        }
        if !card.text.isEmpty {
            Text(verbatim: card.text).lineLimitForTextSize(8).multilineTextAlignment(.leading)
        } else if card.pictures.isEmpty, title == nil {
            Text("Empty entry").foregroundStyle(palette.muted)
        }
        if !card.pictures.isEmpty {
            HStack(spacing: 6) {
                ForEach(card.pictures.prefix(EntryRow.pictureLimit), id: \.self) { path in
                    photo(card.images[path])
                }
            }
            .padding(.top, 2)
            if card.pictures.count > EntryRow.pictureLimit {
                Text("\(card.pictures.count) photos").font(.caption).foregroundStyle(palette.muted)
            }
        }
    }

    /// Smaller only where the row would not fit.
    private func photo(_ image: CGImage?) -> some View {
        palette.chrome
            .aspectRatio(92 / 62, contentMode: .fit)
            .frame(maxWidth: 92)
            .overlay {
                if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// "A year ago" above the timeline: the latest entry of the same day in an earlier year.
struct EarlierYear: View {
    let model: JournalTimelineModel
    let entry: JournalEntry
    let years: Int
    let open: () -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(years) years ago").fontWeight(.semibold)
                if let card = model.cards[entry.path]?.card, !card.text.isEmpty {
                    Text(verbatim: card.text).lineLimitForTextSize(3).multilineTextAlignment(.leading)
                }
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .overlay(alignment: .leading) { palette.accent.frame(width: 3) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.text)
        .padding(.vertical, 8)
        .onAppear { model.show(entry) }
        .onDisappear { model.hide(entry) }
    }
}
