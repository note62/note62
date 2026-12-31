import IndexKit
import SharedUI
import SwiftUI
import TasksKit

/// What the index is doing, in the status bar, whenever it works: the first run, the runs for changes on the disk
/// (a folder copied into the vault) and the background work on the search (docs/09). It is meant to be seen: a
/// spinner and a count on the accent colour, with a bar when the total is known. A failure of the index is a badge in
/// the colour of danger; the files the index skipped or read with a warning have a count and a list of their own.
/// Nothing while the index is idle and healthy.
enum IndexingStatus {
    /// The text of the failure of the index: it could not be opened or read, or a run for changes failed.
    @MainActor static func failure(of session: VaultSession) -> String? {
        if case .failed(let message) = session.indexState { return message }
        return session.indexRunFailure
    }

    /// What the index works on, nil when idle.
    @MainActor static func work(of session: VaultSession) -> IndexWork? {
        if let progress = session.indexProgress {
            switch progress.phase {
            case .scanning: return IndexWork(kind: .scanning, done: 0, total: 0)
            case .writing: return IndexWork(kind: .indexing, done: progress.processed, total: progress.total)
            }
        }
        if session.indexState == .building { return IndexWork(kind: .scanning, done: 0, total: 0) }
        // The notes only: the reading of attachments is shown in Settings › Attachments, not here (#907).
        if let preparation = session.searchPreparation {
            return IndexWork(kind: .preparing, done: preparation.done, total: preparation.total)
        }
        return nil
    }
}

struct IndexWork: Equatable {
    enum Kind { case scanning, indexing, preparing }
    var kind: Kind
    var done: Int
    var total: Int
    var hasTotal: Bool { total > 0 }
}

/// A spinner and the count on the accent colour.
struct IndexWorkBadge: View {
    let work: IndexWork
    let showsText: Bool
    let showsBar: Bool
    @Environment(\.chrome) private var chrome

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 14, height: 14)
            if showsText { label }
            if showsBar, work.hasTotal {
                ProgressView(value: Double(min(work.done, work.total)), total: Double(work.total))
                    .progressViewStyle(.linear).tint(chrome.accent).frame(width: 64)
            }
        }
        .foregroundStyle(chrome.accentText)
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(Capsule().fill(chrome.accentSoft))
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private var label: Text {
        let done = CountText.number(work.done)
        let total = CountText.number(work.total)
        return switch work.kind {
        case .scanning: Text("Scanning the vault…")
        case .indexing: Text("Indexing \(done) of \(total)")
        case .preparing:
            if work.hasTotal {
                Text("Preparing search \(done) of \(total)")
            } else {
                Text("Preparing search…")
            }
        }
    }

    private var help: Text {
        switch work.kind {
        case .scanning, .indexing:
            Text("The vault is being indexed. Tasks, links and search fill in as the notes are done.")
        case .preparing: Text("Notes and attachments are being prepared for the search")
        }
    }
}

/// The count of the files the index skipped or read with a warning (an invalid frontmatter is indexed without
/// properties); a click lists them.
struct IndexProblemsButton: View {
    let count: Int
    let action: () -> Void
    @Environment(\.chrome) private var chrome

    var body: some View {
        StatusItemButton(
            help: "Files the index skipped or read with a warning. The rest of the vault is indexed.", action: action
        ) {
            HStack(spacing: 4) {
                AppIconView(.alert, size: 10.5)
                Text("\(count) indexing problems")
            }
            .foregroundStyle(chrome.danger)
        }
    }
}

/// The list of those files.
struct IndexProblemsPopover: View {
    let problems: [IndexIssue]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Problems found while indexing").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(problems.prefix(200).enumerated()), id: \.offset) { _, problem in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: problem.path).font(.callout)
                            Text(Self.description(of: problem)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if problems.count > 200 {
                        Text("and \(problems.count - 200) more").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 260)
        }
        .padding(12)
        .frame(width: 380)
    }

    /// What happened to the file, in the language of the app; the detail of the system only where it helps.
    static func description(of problem: IndexIssue) -> String {
        switch problem.kind {
        case .symbolicLink: String(localized: "A symbolic link, not followed.")
        case .unreadable: String(localized: "Cannot be read: \(problem.message)")
        case .notUTF8: String(localized: "Not UTF-8 text, not indexed.")
        case .duplicateDirectory: String(localized: "A folder reached under another path, skipped.")
        case .invalidFrontmatter: String(localized: "Invalid frontmatter, indexed without properties.")
        }
    }
}
