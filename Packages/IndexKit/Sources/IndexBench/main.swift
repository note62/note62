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
//
// With `--semantic [seconds]` it also measures the semantic search (docs/17): how fast the model of the system embeds
// chunks (for at most that many seconds, default 60), then the size of the index and the search with vectors for
// all chunks (made by a fast fake embedder, so that the search is measured on the whole vault).

let usage =
    "usage: index-bench <vault folder> [--index-dir <folder>] [--tsv <file>] [--prepare] [--semantic [seconds]]"
    + " [--long-notes]  (--prepare and --long-notes write notes into the vault folder itself, run them on a copy)"
var arguments = Array(CommandLine.arguments.dropFirst())
var semanticSeconds: Double?
if let position = arguments.firstIndex(of: "--semantic") {
    arguments.remove(at: position)
    semanticSeconds = 60
    if position < arguments.count, let seconds = Double(arguments[position]) {
        semanticSeconds = seconds
        arguments.remove(at: position)
    }
}
@MainActor func takeOption(_ name: String) -> String? {
    guard let position = arguments.firstIndex(of: name), position + 1 < arguments.count else { return nil }
    let value = arguments[position + 1]
    arguments.removeSubrange(position...(position + 1))
    return value
}
let indexDirectory = takeOption("--index-dir").map { URL(fileURLWithPath: $0) }
let tsvPath = takeOption("--tsv")
let withLongNotes = arguments.firstIndex(of: "--long-notes").map { arguments.remove(at: $0) } != nil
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

/// The notes of the snippet benchmark (`--long-notes`, issue 225): a word only at the end of a 1 MB note, a word only
/// in the title of a 1 MB note, and 50 notes of about 60 KB (just under the size where the snippet is made by
/// `SnippetBuilder`).
func writeLongNotes(to root: URL) throws {
    let block = "Odstavec o servisu kola a zahradě, žluťoučký kůň a další slova řádku, která nic nehledají.\n"
    func body(_ bytes: Int) -> String {
        var text = ""
        while text.utf8.count < bytes { text += block }
        return text
    }
    let folder = root.appendingPathComponent("Bench", isDirectory: true)
    let medium = folder.appendingPathComponent("Medium", isDirectory: true)
    try FileManager.default.createDirectory(at: medium, withIntermediateDirectories: true)
    let large = body(1_000_000)
    try Data(("# Pozdní shoda\n\n" + large + "\nZvlastnislovo je až na konci.\n").utf8)
        .write(to: folder.appendingPathComponent("Late match.md"))
    // No heading and no frontmatter: the title is the name of the file, so the word is not in the text at all.
    try Data(large.utf8).write(to: folder.appendingPathComponent("Titulkovyvyraz.md"))
    let sixty = body(60_000)
    for number in 1...50 {
        try Data("# Střední \(number)\n\n\(sixty)".utf8).write(to: medium.appendingPathComponent("Note \(number).md"))
    }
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

if withLongNotes { try writeLongNotes(to: URL(fileURLWithPath: folder)) }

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
    let chunkStatus = try await index.embeddingStatus()
    print("chunks \(chunkStatus.chunks)")
    // Idle: the work is done and nothing runs; what the process still holds.
    try await Task.sleep(for: .seconds(2))
    recordMemory("idle, 2 s after indexing")

    // Searches come first, on the index as the first indexing left it (nothing changed it yet).
    // Typical queries, then the ones that match most of the vault (`viz` is in every generated note, `s` is a prefix
    // of most words) and one that matches nothing.
    let typical = ["ukol", "zahrada kolo", "servis", "\"plán\""]
    let worst = ["viz", "souhrn do na", "s", "se", "ser", "nenalezeno"]
    let long = withLongNotes ? ["zvlastnislovo", "titulkovyvyraz", "s", "servis"] : []
    for (group, queries) in [("typical", typical), ("worst", worst), ("long", long)] {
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
    if let seconds = semanticSeconds { try await benchmarkSemantic(vault: vault, index: index, seconds: seconds) }
} catch {
    print("error: \(error)")
    exit(1)
}

/// A fast stand-in for a model: a pseudo-random unit vector of the same size as the one of the system model.
struct RandomEmbedder: TextEmbedder {
    let modelID = "bench.random"
    let dimension = 512

    func embed(_ text: String) throws -> [Float] {
        var state = UInt64(truncatingIfNeeded: text.hashValue) | 1
        var vector = [Float](repeating: 0, count: dimension)
        for index in 0..<dimension {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            vector[index] = Float(Int64(bitPattern: state >> 11) % 2_001 - 1_000)
        }
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return vector.map { $0 / length }
    }
}

func fileSize(_ index: VaultIndex) -> Int {
    // The database and its write-ahead log.
    ["", "-wal"].reduce(0) {
        $0 + ((try? FileManager.default.attributesOfItem(atPath: index.databaseURL.path + $1)[.size] as? Int) ?? 0)
    }
}

func benchmarkSemantic(vault: Vault, index: VaultIndex, seconds: Double) async throws {
    print("--- semantic search")
    try await index.scrub()
    let before = fileSize(index)
    #if canImport(NaturalLanguage)
    if let model = SystemServices.makeEmbedder() {
        let enricher = IndexEnricher(vault: vault, index: index, embedder: model, extractor: nil)
        let started = clock.now
        let task = Task { try await enricher.run() }
        // Until the whole vault is done, or the time is up.
        let deadline = clock.now + .seconds(seconds)
        // Meanwhile the full text search answers (docs/17): the slowest search while the vectors are made.
        var slowestSearch = Duration.zero
        while clock.now < deadline, try await !index.embeddingStatus().isComplete {
            try? await Task.sleep(for: .milliseconds(200))
            let searched = clock.now
            _ = try await index.search("servis kola", limit: 50)
            slowestSearch = max(slowestSearch, searched.duration(to: clock.now))
        }
        task.cancel()
        _ = try? await task.value
        let duration = started.duration(to: clock.now)
        let elapsed = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        let status = try await index.embeddingStatus()
        let rate = Double(status.embedded) / max(elapsed, 1)
        print(
            String(
                format: "system model %@: %d of %d chunks in %.1f s = %.1f chunks/s, whole vault in about %.1f min",
                model.modelID as NSString, status.embedded, status.chunks, elapsed, rate,
                Double(status.chunks) / max(rate, 0.001) / 60))
        let slowest = slowestSearch.formatted(.units(allowed: [.milliseconds]))
        print("full text search while the vectors are made: at most \(slowest)")
    } else {
        print("the system model is not available on this machine")
    }
    #endif
    #if canImport(Vision)
    // The text of the attachments comes after the vectors and is measured on its own.
    if let extractor = SystemServices.makeAttachmentExtractor() {
        let reading = IndexEnricher(vault: vault, index: index, embedder: nil, extractor: extractor)
        let report = try await measure("text of attachments (OCR, PDF)") { try await reading.run() }
        print("attachments read: \(report.attachmentsRead)")
    }
    #endif
    let fake = RandomEmbedder()
    let enricher = IndexEnricher(vault: vault, index: index, embedder: fake, extractor: nil)
    let report = try await measure("vectors for all chunks (fake model)") { try await enricher.run() }
    let status = try await index.embeddingStatus()
    print("embedded \(report.embeddedChunks) of \(status.chunks) chunks, dimension \(fake.dimension)")
    try await index.scrub()  // the log is written into the database file, so that the size is the real one
    let after = fileSize(index)
    print(
        "index with vectors \(after / 1_048_576) MiB (without \(before / 1_048_576) MiB, vectors take "
            + "\(status.embedded * (fake.dimension + 4) / 1_048_576) MiB of raw data)")
    for query in ["oprava kola", "co jsem psal o zahrade", "servis"] {
        let semantic = try await medianMilliseconds(10) {
            _ = try await index.semanticSearch(query, embedder: fake, limit: 50)
        }
        print(String(format: "semantic search %-26@ %10.1f ms (median of 10)", "\"\(query)\"" as NSString, semantic))
        let hybrid = try await medianMilliseconds(10) {
            _ = try await index.hybridSearch(query, embedder: fake, limit: 50)
        }
        print(String(format: "hybrid search %-28@ %10.1f ms (median of 10)", "\"\(query)\"" as NSString, hybrid))
    }
    let again = try await measure("no changes, deep (reads and hashes all)") {
        try await VaultIndexer(vault: vault, index: index).sync(deep: true)
    }
    print("deep run changed anything: \(again.changedAnything)")
}
