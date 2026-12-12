import Foundation
import IndexKit
import TasksKit
import VaultKit

// Measures IndexKit on a vault, for example one made by `Tools/gen-vault --count 10000 --seed 1 <folder>`.
//
//     swift run -c release --package-path Packages/IndexKit index-bench <vault folder>
//
// WARNING: the benchmark edits one note of the vault (it appends a line), so run it on a generated vault only.
//
// `--tsv <file>` also writes every measurement as `name<TAB>value<TAB>unit` (scripts/bench-vault.sh repeats the run and
// takes medians). `--prepare` only adds the notes the application benchmark opens (`Bench/Small note.md`,
// `Bench/Large note.md`, about 1 MB) and exits.

let usage = "usage: index-bench <vault folder> [--index-dir <folder>] [--tsv <file>] [--prepare]"
var arguments = Array(CommandLine.arguments.dropFirst())
@MainActor func takeOption(_ name: String) -> String? {
    guard let position = arguments.firstIndex(of: name), position + 1 < arguments.count else { return nil }
    let value = arguments[position + 1]
    arguments.removeSubrange(position...(position + 1))
    return value
}
let indexDirectory = takeOption("--index-dir").map { URL(fileURLWithPath: $0) }
let tsvPath = takeOption("--tsv")
let prepareOnly = arguments.firstIndex(of: "--prepare").map { arguments.remove(at: $0) } != nil
guard let folder = arguments.first else {
    print(usage)
    exit(2)
}

let clock = ContinuousClock()

/// Every measurement, in the order it was made (written as TSV at the end when asked for).
struct Measurement {
    var name: String
    var value: Double
    var unit: String
}
nonisolated(unsafe) var measurements: [Measurement] = []

func record(_ name: String, _ value: Double, _ unit: String, note: String = "") {
    measurements.append(Measurement(name: name, value: value, unit: unit))
    print(String(format: "%-44@ %10.1f %@%@", name as NSString, value, unit as NSString, note as NSString))
}

func measure<T>(_ label: String, _ body: () async throws -> T) async rethrows -> T {
    let start = clock.now
    let result = try await body()
    let elapsed = start.duration(to: clock.now)
    record(label, Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15, "ms")
    return result
}

func recordMemory(_ label: String) {
    record("memory \(label)", ProcessMemory.megabytes(ProcessMemory.footprint()), "MiB")
}

/// About 1 MB of Markdown of a realistic mix (the same block as the editor benchmarks), and a note of a kilobyte.
func writeBenchNotes(to root: URL) throws {
    let block = """
        ## Sekce o servisu kola

        Odstavec s **tučným**, *kurzívou*, `kódem`, [[Servis kola|odkazem]] a [webem](https://example.com/a_b?x=1) a #tag @2026-12-11.
        Druhý řádek odstavce s ==zvýrazněním==, ~~škrtem~~ a emoji 🚲 a diakritikou: žluťoučký kůň. ^blok

        - [ ] Zavolat do servisu @2026-12-11 09:30 !! #kolo
        - [x] Odeslat fakturu @2026-12-10 done:2026-12-10
            - [ ] Podúkol s [[Poznámka#Nadpis]]
        - Položka seznamu s `kódem`

        > [!warning] Pozor
        > Text calloutu s **tučným** a #tagem.

        | Fáze | Obsah | Kdo |
        | ---- | ----- | --- |
        | 1    | MVP   | Mac |
        | 2    | Sync  | iOS |

        ```swift
        let x = "#neniTag a [[neniOdkaz]]"
        ```

        %% skrytý komentář %%

        Poslední řádek bloku s [badge]{.badge .green} a https://example.com/path#sekce.

        """
    var large = "# Velká poznámka\n\n"
    while large.utf8.count < 1_000_000 { large += block }
    let folder = root.appendingPathComponent("Bench", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(large.utf8).write(to: folder.appendingPathComponent("Large note.md"))
    let small = "# Malá poznámka\n\nKrátký text s [[Servis kola]] a #tag.\n\n- [ ] Zavolat @2026-12-11\n"
    try Data(small.utf8).write(to: folder.appendingPathComponent("Small note.md"))
}

func medianMilliseconds(_ runs: Int, _ body: () async throws -> Void) async rethrows -> Double {
    var times: [Double] = []
    for _ in 0..<runs {
        let start = clock.now
        try await body()
        let elapsed = start.duration(to: clock.now)
        times.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
    }
    return times.sorted()[times.count / 2]
}

if prepareOnly {
    do {
        try writeBenchNotes(to: URL(fileURLWithPath: folder))
        print("prepared \(folder)/Bench")
        exit(0)
    } catch {
        print("error: \(error)")
        exit(1)
    }
}

do {
    recordMemory("at start")
    let vault = try Vault.open(at: URL(fileURLWithPath: folder))
    let directory =
        indexDirectory
        ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("index-bench-\(UUID().uuidString)")
    defer { if indexDirectory == nil { try? FileManager.default.removeItem(at: directory) } }
    let index = try VaultIndex.open(vault: vault, directory: directory)
    let indexer = VaultIndexer(vault: vault, index: index)

    recordMemory("before indexing")
    let report = try await measure("first indexing") { try await indexer.sync() }
    record("memory peak up to the end of indexing", ProcessMemory.megabytes(ProcessMemory.peakFootprint()), "MiB")
    recordMemory("right after indexing")
    let stats = try await index.stats()
    print(
        "notes \(stats.notes), attachments \(stats.attachments), links \(stats.links) (\(stats.unresolvedLinks) unresolved), "
            + "tags \(stats.tags), tasks \(stats.tasks), added \(report.added)")
    let size = (try? FileManager.default.attributesOfItem(atPath: index.databaseURL.path)[.size] as? Int) ?? 0
    record("database size", Double(size) / 1_048_576, "MiB")
    // Idle: the work is done and nothing runs; what the process still holds.
    try await Task.sleep(for: .seconds(2))
    recordMemory("idle, 2 s after indexing")

    // Searches come first, on the index as the first indexing left it (nothing changed it yet).
    // Typical queries, then the ones that match most of the vault (`viz` is in every generated note, `s` is a prefix
    // of most words) and one that matches nothing.
    let typical = ["ukol", "zahrada kolo", "servis", "\"plán\""]
    let worst = ["viz", "souhrn do na", "s", "se", "ser", "nenalezeno"]
    for (group, queries) in [("typical", typical), ("worst", worst)] {
        for query in queries {
            let median = try await medianMilliseconds(20) { _ = try await index.search(query) }
            record("search \(group) \"\(query)\" (median of 20)", median, "ms")
        }
    }
    _ = try await measure("no changes (scan and compare)") { try await indexer.sync() }
    _ = try await measure("no changes, deep (reads and hashes all)") { try await indexer.sync(deep: true) }

    guard let victim = try await index.notes().first else { fatalError("empty vault") }
    let url = URL(fileURLWithPath: vault.rootURL.path + "/" + victim.path)
    var changeTimes: [Double] = []
    for round in 0..<9 {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\nRound \(round) [[\(victim.title)]] #bench\n- [ ] Bench \(round)\n".utf8))
        try handle.close()
        let start = clock.now
        try await indexer.apply([.changed(victim.path)])
        let elapsed = start.duration(to: clock.now)
        changeTimes.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
    }
    record("one note changed (median of 9)", changeTimes.sorted()[4], "ms")

    guard let target = try await index.notes().dropFirst(100).first else { fatalError("too few notes") }
    record(
        "backlinks of one note", try await medianMilliseconds(20) { _ = try await index.backlinks(to: target.id) }, "ms"
    )
    record("all unresolved links", try await medianMilliseconds(5) { _ = try await index.unresolvedLinks() }, "ms")
    record("all tags", try await medianMilliseconds(5) { _ = try await index.tags() }, "ms")
    let context = TaskViewContext(today: TaskDate(year: 2026, month: 12, day: 10)!)
    for view in [TaskView.today, .upcoming, .noDate] {
        let median = try await medianMilliseconds(5) {
            _ = try await index.tasks(TaskQuery(view: view), context: context)
        }
        record("tasks view \(view.rawValue)", median, "ms")
    }
    recordMemory("at the end")
    if let tsvPath {
        let text = measurements.map { "\($0.name)\t\($0.value)\t\($0.unit)" }.joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: URL(fileURLWithPath: tsvPath))
    }
} catch {
    print("error: \(error)")
    exit(1)
}
