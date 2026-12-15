import Foundation
import Testing

@testable import ViewsKit

/// A small deterministic generator (SplitMix64), so a failing definition can be reproduced from its seed.
private struct Random {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }

    mutating func chance(_ percent: Int) -> Bool { int(1...100) <= percent }

    mutating func pick<T>(_ items: [T]) -> T { items[int(0...(items.count - 1))] }
}

/// Definitions made of awkward texts: render, parse, and the same definition has to come out.
@Suite struct RoundTripTests {
    private static let pieces = [
        "a", "b", "Z", "é", "c\u{030C}", " ", "'", "\"", ",", ":", "[", "]", "#", "=", "<", ">", "!", "-", "and",
        " and ", "a zároveň", "\\", "(", ")", "1", "\u{00A0}", "contains", "is empty", "desc", "}", "{", "%", "x y",
    ]

    private static func text(_ random: inout Random, allowEmpty: Bool = false) -> String {
        var text = ""
        for _ in 0..<random.int(1...6) { text += random.pick(pieces) }
        if !allowEmpty { text = text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return text
    }

    /// A name of a column or a property: not empty, no whitespace at the ends.
    private static func name(_ random: inout Random) -> String {
        var name = text(&random)
        while name.isEmpty { name = text(&random) }
        return name
    }

    /// A folder or a tag: normalized, without `/`, not starting with `#`.
    private static func path(_ random: inout Random) -> String {
        var path = name(&random).replacingOccurrences(of: "/", with: "-").precomposedStringWithCanonicalMapping
        while path.hasPrefix("#") { path.removeFirst() }
        return path.trimmingCharacters(in: .whitespaces).isEmpty ? "x" : path.trimmingCharacters(in: .whitespaces)
    }

    private static func filter(_ random: inout Random) -> ViewFilter {
        let field = name(&random)
        let value = text(&random, allowEmpty: true)
        let conditions: [FilterCondition] = [
            .equals(value), .notEquals(value), .less(value), .lessOrEqual(value), .greater(value),
            .greaterOrEqual(value), .contains(value), .isEmpty, .isNotEmpty,
            .withinLastDays(random.chance(20) ? Int.max : random.int(1...400)),
        ]
        return ViewFilter(field: field, condition: random.pick(conditions))
    }

    private static func unique(_ count: Int, _ random: inout Random, _ make: (inout Random) -> String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for _ in 0..<count {
            let item = make(&random)
            if seen.insert(item.precomposedStringWithCanonicalMapping.lowercased()).inserted { result.append(item) }
        }
        return result
    }

    private static func definition(_ random: inout Random) -> ViewDefinition {
        var source = ViewSource()
        if random.chance(50) { source.folder = path(&random) }
        source.includesSubfolders = random.chance(70)
        for tag in unique(random.int(0...2), &random, path) where !source.tags.contains(tag) { source.tags.append(tag) }
        let filters = (0..<random.int(0...3)).map { _ in filter(&random) }
        let layout: ViewLayout
        var sort: [ViewSort] = []
        var limit: Int?
        switch random.int(0...3) {
        case 0:
            var table = TableLayout()
            let names = unique(random.int(0...4), &random, name)
            table.columns = names.map {
                ViewColumn(name: $0, type: random.chance(40) ? random.pick(ViewValueType.allCases) : nil)
            }
            if random.chance(40) {
                table.group = ViewSort(column: name(&random), direction: random.chance(50) ? .ascending : .descending)
            }
            table.totals = (0..<random.int(0...2)).map { _ in
                ViewTotal(column: name(&random), operation: random.pick(TotalOperation.allCases))
            }
            layout = .table(table)
        case 1:
            let lanes = unique(random.int(0...4), &random, name)
            layout = .kanban(
                KanbanLayout(
                    items: .notes, by: .property(name(&random)), lanes: lanes,
                    wip: random.chance(40) ? random.int(1...50) : nil))
        case 2:
            let states = ["open", "in-progress", "done", "cancelled", "postponed"]
            let lanes = Array(states.prefix(random.int(0...5)))
            let byTag = random.chance(50)
            let tagLanes = unique(random.int(1...4), &random, name)
            layout = .kanban(
                KanbanLayout(
                    items: .tasks, by: byTag ? .tag : .state, lanes: byTag ? tagLanes : lanes,
                    wip: random.chance(40) ? random.int(1...50) : nil))
        default:
            layout = .calendar(CalendarLayout(dailyFolder: random.chance(50) ? path(&random) : nil))
        }
        if case .calendar = layout {
            // A calendar has nothing to sort or to limit.
        } else {
            sort = (0..<random.int(0...3)).map { _ in
                ViewSort(column: name(&random), direction: random.chance(50) ? .ascending : .descending)
            }
            if random.chance(40) { limit = random.int(1...10_000) }
        }
        return ViewDefinition(source: source, filters: filters, sort: sort, limit: limit, layout: layout)
    }

    @Test func randomDefinitionsReadBackAsThemselves() {
        for seed in 1...1500 {
            var random = Random(state: UInt64(seed))
            let definition = Self.definition(&random)
            let block = definition.blockText
            switch ViewDefinition.parse(block: block) {
            case .success(let again):
                #expect(again == definition, "seed \(seed):\n\(block)")
            case .failure(let error):
                Issue.record("seed \(seed): \(error)\n\(block)")
            }
            // Writing it again gives the same text.
            if case .success(let again) = ViewDefinition.parse(block: block) {
                #expect(again.blockText == block, "seed \(seed)")
            }
        }
    }
}
