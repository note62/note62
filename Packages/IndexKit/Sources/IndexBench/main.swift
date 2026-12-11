import Foundation
import IndexKit
import TasksKit
import VaultKit

// Measures IndexKit on a vault, for example one made by `Tools/gen-vault --count 10000 --seed 1 <folder>`.
//
//     swift run -c release --package-path Packages/IndexKit index-bench <vault folder>
//
// WARNING: the benchmark edits one note of the vault (it appends a line), so run it on a generated vault only.

let usage = "usage: index-bench <vault folder> [--index-dir <folder>]"
var arguments = Array(CommandLine.arguments.dropFirst())
var indexDirectory: URL?
if let position = arguments.firstIndex(of: "--index-dir"), position + 1 < arguments.count {
    indexDirectory = URL(fileURLWithPath: arguments[position + 1])
    arguments.removeSubrange(position...(position + 1))
}
guard let folder = arguments.first else {
    print(usage)
    exit(2)
}

let clock = ContinuousClock()

func measure<T>(_ label: String, _ body: () async throws -> T) async rethrows -> T {
    let start = clock.now
    let result = try await body()
    let elapsed = start.duration(to: clock.now)
    let milliseconds = Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
    print(String(format: "%-44@ %10.1f ms", label as NSString, milliseconds))
    return result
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

do {
    let vault = try Vault.open(at: URL(fileURLWithPath: folder))
    let directory =
        indexDirectory
        ?? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("index-bench-\(UUID().uuidString)")
    defer { if indexDirectory == nil { try? FileManager.default.removeItem(at: directory) } }
    let index = try VaultIndex.open(vault: vault, directory: directory)
    let indexer = VaultIndexer(vault: vault, index: index)

    let report = try await measure("full indexing") { try await indexer.sync() }
    let stats = try await index.stats()
    print(
        "notes \(stats.notes), attachments \(stats.attachments), links \(stats.links) (\(stats.unresolvedLinks) unresolved), "
            + "tags \(stats.tags), tasks \(stats.tasks), added \(report.added)")
    let size = (try? FileManager.default.attributesOfItem(atPath: index.databaseURL.path)[.size] as? Int) ?? 0
    print("database \(size / 1024) KiB")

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
    print(String(format: "%-44@ %10.1f ms (median of 9)", "one note changed" as NSString, changeTimes.sorted()[4]))

    for query in ["ukol", "zahrada kolo", "servis", "\"plán\"", "nenalezeno"] {
        let median = try await medianMilliseconds(20) { _ = try await index.search(query) }
        print(String(format: "search %-37@ %10.2f ms (median of 20)", "\"\(query)\"" as NSString, median))
    }
    guard let target = try await index.notes().dropFirst(100).first else { fatalError("too few notes") }
    let backlinks = try await medianMilliseconds(20) { _ = try await index.backlinks(to: target.id) }
    print(String(format: "%-44@ %10.2f ms", "backlinks of one note" as NSString, backlinks))
    let unresolved = try await medianMilliseconds(5) { _ = try await index.unresolvedLinks() }
    print(String(format: "%-44@ %10.2f ms", "all unresolved links" as NSString, unresolved))
    let tags = try await medianMilliseconds(5) { _ = try await index.tags() }
    print(String(format: "%-44@ %10.2f ms", "all tags" as NSString, tags))
    let context = TaskViewContext(today: TaskDate(year: 2026, month: 12, day: 10)!)
    for view in [TaskView.today, .upcoming, .noDate] {
        let median = try await medianMilliseconds(5) {
            _ = try await index.tasks(TaskQuery(view: view), context: context)
        }
        print(String(format: "tasks view %-33@ %10.2f ms", view.rawValue as NSString, median))
    }
} catch {
    print("error: \(error)")
    exit(1)
}
