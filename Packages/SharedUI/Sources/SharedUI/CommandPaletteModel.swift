import Foundation
import Observation

/// A command of the app that the palette lists (the app builds the list; titles are already localized).
public struct PaletteCommand: Identifiable, Sendable {
    public let id: String
    public let title: String
    /// The shortcut as the menu shows it (`⌘N`), if there is one.
    public let shortcut: String?
    public let isEnabled: Bool
    public let perform: @MainActor @Sendable () -> Void

    public init(
        id: String, title: String, shortcut: String? = nil, isEnabled: Bool = true,
        perform: @escaping @MainActor @Sendable () -> Void
    ) {
        self.id = id
        self.title = title
        self.shortcut = shortcut
        self.isEnabled = isEnabled
        self.perform = perform
    }
}

/// The model of the command palette (⌘⇧P): fuzzy search in the titles of the commands that can run now. An
/// empty query lists the commands used last first, then the others by title.
@MainActor
@Observable
public final class CommandPaletteModel {
    public var query = "" {
        didSet { if query != oldValue { refresh() } }
    }
    public private(set) var results: [PaletteCommand] = []
    public private(set) var selectedIndex = 0

    @ObservationIgnored private let commands: [PaletteCommand]
    @ObservationIgnored private var recent: [String]
    /// Called with the ids of the commands used last after one was run (to remember them).
    @ObservationIgnored private let didChangeRecent: ([String]) -> Void

    public init(
        commands: [PaletteCommand], recent: [String] = [], didChangeRecent: @escaping ([String]) -> Void = { _ in }
    ) {
        self.commands = commands.filter(\.isEnabled)
        self.recent = recent
        self.didChangeRecent = didChangeRecent
        refresh()
    }

    public var selected: PaletteCommand? {
        results.indices.contains(selectedIndex) ? results[selectedIndex] : nil
    }

    public func moveSelection(by offset: Int) {
        guard !results.isEmpty else { return }
        selectedIndex = min(max(selectedIndex + offset, 0), results.count - 1)
    }

    public func select(_ index: Int) {
        if results.indices.contains(index) { selectedIndex = index }
    }

    /// Runs the selected command (the caller closes the palette first, so the command acts on the window).
    public func runSelected() -> PaletteCommand? {
        guard let command = selected else { return nil }
        recent.removeAll { $0 == command.id }
        recent.insert(command.id, at: 0)
        if recent.count > 10 { recent.removeLast() }
        didChangeRecent(recent)
        return command
    }

    private func refresh() {
        let words = FuzzyMatcher.words(query)
        let rank = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        var ranked: [(command: PaletteCommand, score: Double)] = []
        for command in commands {
            if words.isEmpty {
                ranked.append((command, 0))
            } else if let score = FuzzyMatcher.score(words: words, in: command.title) {
                ranked.append((command, score))
            }
        }
        ranked.sort { lhs, rhs in
            if words.isEmpty {
                switch (rank[lhs.command.id], rank[rhs.command.id]) {
                case (let left?, let right?): return left < right
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil): break
                }
            } else if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            let order = lhs.command.title.localizedStandardCompare(rhs.command.title)
            return order == .orderedAscending
        }
        results = ranked.map(\.command)
        selectedIndex = 0
    }
}
