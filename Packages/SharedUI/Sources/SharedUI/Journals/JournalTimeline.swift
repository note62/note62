#if os(macOS)
import SwiftUI
import ThemeKit
import VaultKit

/// The timeline of a journal on the Mac (ADR 0015, docs/09): "A year ago" and the days, the newest first. An entry is
/// read only while its card is on the screen.
struct JournalTimeline: View {
    let model: JournalTimelineModel
    let open: (_ path: String, _ inNewTab: Bool) -> Void
    @Environment(\.themePalette) private var palette

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            if let past = model.earlierYears.first, let entry = past.entries.first { yearsAgo(past.date, entry) }
            if model.days.isEmpty {
                Text("Nothing here yet. The first entry can be a single sentence.")
                    .font(palette.font(13))
                    .foregroundStyle(palette.muted)
            }
            ForEach(model.days) { day in
                ThinDivider(palette: palette)
                HStack(alignment: .top, spacing: 14) {
                    date(day.date)
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(day.entries) { card(of: $0) }
                    }
                }
                .padding(.vertical, 12)
            }
        }
    }

    /// The latest entry of this day in an earlier year.
    private func yearsAgo(_ date: JournalDate, _ entry: JournalEntry) -> some View {
        let years = (model.today?.year ?? date.year) - date.year
        return VStack(alignment: .leading, spacing: 6) {
            (years == 1 ? Text("A year ago") : Text("\(years) years ago"))
                .font(palette.font(13, .semibold))
                .accessibilityAddTraits(.isHeader)
            card(of: entry, lines: 3)
        }
        .padding(.leading, 12)
        .padding(.vertical, 2)
        .overlay(alignment: .leading) { Rectangle().fill(palette.accent).frame(width: 3) }
        .padding(.bottom, 16)
    }

    /// The day and the month; the year only when it is not the one of today.
    private func date(_ date: JournalDate) -> some View {
        VStack(spacing: 2) {
            Text(date.day, format: .number).font(palette.font(20, .semibold))
            Group {
                Text(verbatim: JournalText.month(date))
                if date.year != model.today?.year { Text(verbatim: String(date.year)) }
            }
            .font(palette.font(12))
            .foregroundStyle(palette.muted)
        }
        .monospacedDigit()
        .frame(width: 46)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: JournalText.day(date)))
        .accessibilityAddTraits(.isHeader)
    }

    private func card(of entry: JournalEntry, lines: Int = 8) -> some View {
        Button {
            open(entry.path, false)
        } label: {
            JournalCardView(
                entry: entry, state: model.cards[entry.path], lines: lines, pictureLimit: model.pictureLimit)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open") { open(entry.path, false) }
            Button("Open in New Tab") { open(entry.path, true) }
        }
        .onAppear { model.show(entry) }
        .onDisappear { model.hide(entry) }
    }
}

/// An entry in the timeline: the place, the beginning of the text and the first pictures.
private struct JournalCardView: View {
    let entry: JournalEntry
    let state: JournalCardState?
    let lines: Int
    let pictureLimit: Int
    @Environment(\.themePalette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch state {
            case .card(let card): content(card)
            case .locked: word(Text("This entry is locked."))
            case .failed: word(Text("This entry cannot be read."))
            // Its line keeps its height while the entry is read.
            case nil: word(Text(verbatim: " "))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func content(_ card: JournalCard) -> some View {
        if let place = card.place {
            Text(verbatim: place).font(palette.font(12)).foregroundStyle(palette.muted).lineLimit(1)
        }
        if !card.text.isEmpty {
            Text(verbatim: card.text).font(palette.font(13)).lineLimit(lines).lineSpacing(3)
        } else if card.pictures.isEmpty {
            word(Text("Empty entry"))
        }
        let images = card.pictures.compactMap { card.images[$0] }
        let count = Text("\(card.pictures.count) photos")
        if !images.isEmpty {
            HStack(spacing: 6) {
                ForEach(Array(images.enumerated()), id: \.offset) { _, image in
                    // The picture fills its frame, so it says nothing about the size of the row.
                    Color.clear
                        .frame(maxWidth: 120)
                        .frame(height: 80)
                        .overlay {
                            Image(decorative: image, scale: 1).resizable().scaledToFill()
                        }
                        .clipShape(RoundedRectangle(cornerRadius: AppButtonStyle.radius, style: .continuous))
                }
            }
            .padding(.top, 2)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(count)
            if card.pictures.count > pictureLimit { word(count).accessibilityHidden(true) }
        }
    }

    private func word(_ text: Text) -> some View {
        text.font(palette.font(13)).foregroundStyle(palette.muted)
    }
}
#endif
