import Network
import SharedUI
import SwiftUI
import ThemeKit
import VaultKit

extension EnvironmentValues {
    /// The place of the phone a view belongs to (nil on the tablet).
    @Entry var phonePlace: AppPlace?
    /// The bar of the phone shows the status line, so the note does without its footer.
    @Entry var showsBarStatus = false
}

/// Which places of the phone have a note on screen: the note column says when it comes and goes.
@MainActor
@Observable
final class PhoneNoteScreens {
    private var shown: [AppPlace: Int] = [:]

    func appeared(in place: AppPlace?) {
        if let place { shown[place, default: 0] += 1 }
    }

    func disappeared(from place: AppPlace?) {
        if let place { shown[place, default: 0] -= 1 }
    }

    func showsNote(in place: AppPlace) -> Bool { shown[place, default: 0] > 0 }
}

/// Whether the phone has no network at all.
@MainActor
@Observable
final class PhoneNetwork {
    private(set) var isOffline = false

    /// Watches until the task that runs it is cancelled.
    func watch() async {
        for await path in NWPathMonitor() {
            isOffline = path.status == .unsatisfied
        }
    }
}

/// The status line under the icons of the bar (#1379, docs/09). It lies in the space of the home indicator and takes
/// no touches, so the bar keeps its height and the system keeps its gesture.
struct PlaceStatusLine: View {
    static let height: CGFloat = 20

    let session: VaultSession
    let showsNote: Bool
    let place: AppPlace
    let network: PhoneNetwork
    @State private var notes: Int?
    @State private var words = PhoneWordCount()
    @Environment(\.themePalette) private var theme

    /// The line lies on the bottom bar.
    private var palette: ThemePalette { theme.bottomBar.palette }

    private struct NoteText: Equatable {
        var path: String
        var text: String
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            line(PhoneStatusLine.parts(screen, sync: sync, now: context.date))
        }
        // Larger sizes do not fit above the home indicator.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .frame(maxWidth: .infinity)
        .frame(height: Self.height)
        // Clear of the round corners of the screen.
        .padding(.horizontal, 40)
        .task(id: session.indexRevision) { notes = await session.indexedNoteCount() }
        .task(id: noteText) {
            guard let note = noteText else { return }
            await words.update(path: note.path, text: note.text)
        }
        .allowsHitTesting(false)
    }

    private var noteText: NoteText? {
        guard showsNote, let note = session.openNote else { return nil }
        return NoteText(path: note.path, text: note.text)
    }

    private var screen: PhoneStatusLine.Screen {
        if showsNote {
            let note = session.openNote
            return .note(words: note == nil ? nil : words.words, save: note?.status)
        }
        if place == .tasks {
            return .tasks(overdue: session.taskCounts.overdue, today: session.taskCounts.today)
        }
        return .list(notes: notes)
    }

    private var sync: PhoneStatusLine.Sync {
        guard let service = session.sync else { return .notSetUp }
        return PhoneStatusLine.Sync(
            isEnabled: service.account.isEnabled, isTested: service.account.isTested, indicator: service.indicator,
            needsDecision: service.firstSyncQuestion != nil, lastRun: service.lastRun, isOffline: network.isOffline)
    }

    @ViewBuilder private func line(_ parts: [PhoneStatusLine.Part]) -> some View {
        if !parts.isEmpty {
            let shortenings = PhoneStatusLine.shortenings(parts)
            ViewThatFits(in: .horizontal) {
                ForEach(shortenings.indices, id: \.self) { index in
                    text(shortenings[index]).fixedSize()
                }
                // Not even the shortest fits: it is cut at the end.
                text(shortenings[shortenings.count - 1])
            }
            .font(.caption2)
            .monospacedDigit()
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: parts.map(\.text).joined(separator: ", ")))
        }
    }

    private func text(_ parts: [PhoneStatusLine.Part]) -> some View {
        HStack(spacing: 4) {
            ForEach(parts.indices, id: \.self) { index in
                if index > 0 { Text(verbatim: "·").foregroundStyle(palette.muted) }
                part(parts[index])
            }
        }
    }

    @ViewBuilder private func part(_ part: PhoneStatusLine.Part) -> some View {
        switch part.tone {
        case .plain:
            Text(verbatim: part.text).foregroundStyle(palette.muted)
        case .overdue, .attention:
            Text(verbatim: part.text).foregroundStyle(palette.dangerText)
        case .saveFailed:
            HStack(spacing: 3) {
                AppIconView(.alert, size: 11)
                Text(verbatim: part.text)
            }
            .foregroundStyle(theme.bottomBar.failure)
        }
    }
}
