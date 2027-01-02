import Foundation

/// The places the person chose for the bottom bar of the iPhone, in their order; all others are in the menu
/// (docs/09, "iPhone"). Kept on the device under `storageKey`. The rail of the iPad does not follow it.
public struct PhoneBarChoice: Equatable, Sendable {
    public static let storageKey = "phone.bottomBar"
    /// The most places the bar holds.
    public static let limit = 5

    /// A row of the list of the settings: the places of the bar, the heading of the menu, the places of the menu.
    public enum Row: Hashable, Sendable {
        case place(AppPlace)
        case menuHeading
    }

    /// The chosen places of the bar, also those the vault cannot show now. Notes is always one of them.
    public private(set) var bar: [AppPlace]

    /// A stored choice of another version of the app: a place this one does not know is left out, a place it does
    /// not name is in the menu. Without Notes it gets Notes, without any known place the standard one.
    public init(stored: String = "") {
        var places: [AppPlace] = []
        for key in stored.split(separator: ",") {
            guard let place = AppPlace(key: String(key)), !places.contains(place) else { continue }
            places.append(place)
        }
        guard !places.isEmpty else {
            bar = AppPlace.shown(hasHomePage: true, dailyNotes: true)
            return
        }
        if !places.contains(.notes) {
            places.insert(.notes, at: min(places.count, Self.limit - 1))
        } else if let notes = places.firstIndex(of: .notes), notes >= Self.limit {
            places.remove(at: notes)
            places.insert(.notes, at: Self.limit - 1)
        }
        bar = Array(places.prefix(Self.limit))
    }

    public var stored: String { bar.map(\.key).joined(separator: ",") }

    /// All the other places, in the order of the app.
    public var menu: [AppPlace] { AppPlace.allCases.filter { !bar.contains($0) } }

    public var rows: [Row] { bar.map(Row.place) + [.menuHeading] + menu.map(Row.place) }

    /// The bar on screen: Home only with a home page, Today only with daily notes on.
    public func bar(hasHomePage: Bool, dailyNotes: Bool) -> [AppPlace] {
        bar.filter { $0.isOffered(hasHomePage: hasHomePage, dailyNotes: dailyNotes) }
    }

    /// The places of the menu on screen: not those that are in the strip of Notes.
    public func menu(hasHomePage: Bool, dailyNotes: Bool) -> [AppPlace] {
        menu.filter {
            $0.isOffered(hasHomePage: hasHomePage, dailyNotes: dailyNotes) && NotesSection(place: $0) == nil
        }
    }

    /// A row dragged from `source` to before the row at `destination` (as `onMove` of a list says it). Returns
    /// `false`, and changes nothing, when Notes would leave the bar or the bar would hold too many places. The menu
    /// keeps its own order.
    @discardableResult
    public mutating func moveRow(from source: Int, to destination: Int) -> Bool {
        var rows = rows
        guard rows.indices.contains(source), (0...rows.count).contains(destination), rows[source] != .menuHeading
        else { return false }
        let row = rows.remove(at: source)
        rows.insert(row, at: destination > source ? destination - 1 : destination)
        let places = rows.prefix { $0 != .menuHeading }.compactMap { row -> AppPlace? in
            if case .place(let place) = row { place } else { nil }
        }
        guard places.contains(.notes), places.count <= Self.limit, places != bar else { return false }
        bar = places
        return true
    }

    /// One step up or down in the list of the settings (the actions of VoiceOver). A step over the heading of the
    /// menu takes the place out of the bar or into it.
    @discardableResult
    public mutating func move(_ place: AppPlace, up: Bool) -> Bool {
        guard let index = rows.firstIndex(of: .place(place)) else { return false }
        return moveRow(from: index, to: up ? index - 1 : index + 2)
    }

    /// Puts a place of the menu at the end of the bar, or takes a place of the bar to the menu.
    @discardableResult
    public mutating func setInBar(_ place: AppPlace, _ inBar: Bool) -> Bool {
        if inBar {
            guard !bar.contains(place), bar.count < Self.limit else { return false }
            bar.append(place)
        } else {
            guard bar.contains(place), place != .notes else { return false }
            bar.removeAll { $0 == place }
        }
        return true
    }
}
