import Foundation

/// The places the person chose for the bottom bar of the iPhone, in their order; all others are in the
/// strip of Notes or in More (docs/09, "iPhone"). Kept on the device under `storageKey`. The rail of the iPad does not follow it.
public struct PhoneBarChoice: Equatable, Sendable {
    public static let storageKey = "phone.bottomBar"
    /// The most places the bar holds; More, which always ends it, is not one of them.
    public static let limit = 5
    /// Stored for a bar without places, because an empty text is no choice. An older version does not know it and shows
    /// the bar of the start.
    private static let emptyBar = "none"

    /// A row of the list of the settings: the places of the bar, More, the heading of the others, the others.
    public enum Row: Hashable, Sendable {
        case place(AppPlace)
        case more
        case othersHeading
    }

    /// The chosen places of the bar, also those the vault cannot show now. It may be empty: then only More is there.
    public private(set) var bar: [AppPlace]

    /// A stored choice of another version of the app: a place this one does not know is left out, a place it does
    /// not name is not in the bar. Without any known place it is the bar of the start.
    public init(stored: String = "") {
        var places: [AppPlace] = []
        for key in stored.split(separator: ",") {
            guard let place = AppPlace(key: String(key)), !places.contains(place) else { continue }
            places.append(place)
        }
        if places.isEmpty, stored != Self.emptyBar {
            places = AppPlace.shown(hasHomePage: true, dailyNotes: true)
        }
        bar = Array(places.prefix(Self.limit))
    }

    public var stored: String { bar.isEmpty ? Self.emptyBar : bar.map(\.key).joined(separator: ",") }

    /// All the other places: those that More lists in its order, then those of the strip of Notes in the order of the
    /// strip.
    public var others: [AppPlace] {
        (AppPlace.allCases.filter { NotesSection(place: $0) == nil } + NotesSection.allCases.compactMap(\.place))
            .filter { !bar.contains($0) }
    }

    public var rows: [Row] { bar.map(Row.place) + [.more, .othersHeading] + others.map(Row.place) }

    /// The bar on screen: Home only with a home page, Today only with daily notes on.
    public func bar(hasHomePage: Bool, dailyNotes: Bool) -> [AppPlace] {
        bar.filter { $0.isOffered(hasHomePage: hasHomePage, dailyNotes: dailyNotes) }
    }

    /// The places that More lists (``AppPlace/more(bar:hasHomePage:dailyNotes:)``).
    public func more(hasHomePage: Bool, dailyNotes: Bool) -> [AppPlace] {
        AppPlace.more(bar: bar, hasHomePage: hasHomePage, dailyNotes: dailyNotes)
    }

    /// A row dragged from `source` to before the row at `destination` (as `onMove` of a list says it). What is above the
    /// heading is in the bar, also below More, which stays the last one. Returns `false`, and changes nothing, when the
    /// bar would hold too many places. The others keep their own order.
    @discardableResult
    public mutating func moveRow(from source: Int, to destination: Int) -> Bool {
        var rows = rows
        guard rows.indices.contains(source), (0...rows.count).contains(destination), case .place = rows[source]
        else { return false }
        let row = rows.remove(at: source)
        rows.insert(row, at: destination > source ? destination - 1 : destination)
        let places = rows.prefix { $0 != .othersHeading }.compactMap { row -> AppPlace? in
            if case .place(let place) = row { place } else { nil }
        }
        guard places.count <= Self.limit, places != bar else { return false }
        bar = places
        return true
    }

    /// One step up or down in the list of the settings (the actions of VoiceOver). A step over More and the heading of
    /// the others takes the place out of the bar or into it.
    @discardableResult
    public mutating func move(_ place: AppPlace, up: Bool) -> Bool {
        guard let index = rows.firstIndex(of: .place(place)) else { return false }
        if up { return moveRow(from: index, to: index - 1) }
        return moveRow(from: index, to: place == bar.last ? index + 3 : index + 2)
    }

    /// Puts a place at the end of the bar, or takes it out of the bar.
    @discardableResult
    public mutating func setInBar(_ place: AppPlace, _ inBar: Bool) -> Bool {
        if inBar {
            guard !bar.contains(place), bar.count < Self.limit else { return false }
            bar.append(place)
        } else {
            guard bar.contains(place) else { return false }
            bar.removeAll { $0 == place }
        }
        return true
    }
}
