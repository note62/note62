import Foundation
import GitKit
import SharedUI
import VaultKit

/// The Git repository of the vault as the history of a note reads it (`NoteHistoryModel`).
struct GitNoteHistoryRepository: NoteHistoryRepository {
    let reader: any GitStateReading

    func commits(of path: String) async -> [NoteHistoryCommit] {
        let commits = (try? await reader.history(of: path, limit: 100)) ?? []
        return commits.map {
            NoteHistoryCommit(id: $0.id, summary: $0.summary, authorName: $0.authorName, date: $0.date)
        }
    }

    func differsFromHead(_ path: String, current: String) async -> Bool {
        let state = try? await GitHeadComparison.compare(
            reader: reader, path: path, current: current, normalize: NoteText.withLineFeeds)
        if case .differs? = state { return true }
        return false
    }

    func headText(of path: String) async -> NoteHistoryText {
        guard let data = try? await reader.contents(of: path, at: .head, maxBytes: 2_000_000) else { return .missing }
        return String(data: data, encoding: .utf8).map { .text($0) } ?? .notText
    }

    func text(of path: String, commit: String) async -> NoteHistoryText {
        switch try? await GitVersionText.load(reader: reader, path: path, commit: commit) {
        case .text(let text)?: .text(text)
        case .notText?: .notText
        case .tooLarge?: .tooLarge
        case .missing?, nil: .missing
        }
    }
}
