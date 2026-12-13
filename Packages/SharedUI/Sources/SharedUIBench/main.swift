import Foundation
import Observation
import SharedUI
import VaultKit

// Measures what the window of a vault does (docs/21): the time from opening the vault to the tree on the screen, the
// first indexing and the start with a finished index, switching between notes (a small and a 1 MB one), and the
// memory of the process. No window is drawn: this is the model the window shows (`VaultSession`), with the real file
// watcher and the real index.
//
//     swift run -c release --package-path Packages/SharedUI shared-ui-bench <vault folder> --index-dir <folder>
//
// The vault is a generated one (`Tools/gen-vault`) after `index-bench --prepare`, which adds the 1 MB note. Nothing
// is written to the vault. Without `--index-dir` the index is off (start and switching notes only).
// `--tsv <file>` writes every measurement as `name<TAB>value<TAB>unit` for scripts/bench-vault.sh.

let usage = "usage: shared-ui-bench <vault folder> [--index-dir <folder>] [--tsv <file>]"
var arguments = Array(CommandLine.arguments.dropFirst())
@MainActor func takeOption(_ name: String) -> String? {
    guard let position = arguments.firstIndex(of: name), position + 1 < arguments.count else { return nil }
    let value = arguments[position + 1]
    arguments.removeSubrange(position...(position + 1))
    return value
}
let indexDirectory = takeOption("--index-dir").map { URL(fileURLWithPath: $0) }
let tsvPath = takeOption("--tsv")
guard let folder = arguments.first else {
    print(usage)
    exit(2)
}

let clock = ContinuousClock()
struct Measurement {
    var name: String
    var value: Double
    var unit: String
}
nonisolated(unsafe) var measurements: [Measurement] = []

func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

func record(_ name: String, _ value: Double, _ unit: String) {
    measurements.append(Measurement(name: name, value: value, unit: unit))
    print(String(format: "%-48@ %10.1f %@", name as NSString, value, unit as NSString))
}

func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

/// Waits until `condition` holds; it is asked again each time something it reads changes (no polling interval in
/// the measured time). A cancelled task stops waiting (the condition may still not hold then).
@MainActor
func waitUntil(watching watch: @MainActor @escaping () -> Void, _ condition: @MainActor () -> Bool) async {
    while !condition() {
        if Task.isCancelled { return }
        let gate = WakeUpGate()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                gate.install(continuation)
                withObservationTracking(watch) { gate.fire() }
            }
        } onCancel: {
            gate.fire()
        }
    }
}

/// Resumes one continuation, once, whichever of a change or the cancellation comes first.
private final class WakeUpGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var fired = false

    func install(_ continuation: CheckedContinuation<Void, Never>) {
        let resumeNow = lock.withLock { () -> Bool in
            if fired { return true }
            self.continuation = continuation
            return false
        }
        if resumeNow { continuation.resume() }
    }

    func fire() {
        let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            fired = true
            defer { continuation = nil }
            return continuation
        }
        pending?.resume()
    }
}

@MainActor
func notePaths(of session: VaultSession) -> [String] {
    var result: [String] = []
    func walk(_ item: TreeItem) {
        if item.kind == .note { result.append(item.id) }
        item.children.forEach(walk)
    }
    walk(session.root)
    return result.sorted()
}

/// Selects `path` and returns the milliseconds until the note is in the model of the editor.
@MainActor
func switchTo(_ path: String, in session: VaultSession) async -> Double {
    let start = clock.now
    session.select(path)
    await waitUntil(
        watching: {
            _ = session.openNote?.path; _ = session.note
        },
        { session.openNote?.path == path })
    return milliseconds(start.duration(to: clock.now))
}

let root = URL(fileURLWithPath: folder)
record("model memory at start", ProcessMemory.megabytes(ProcessMemory.footprint()), "MiB")

// Start: from the first call to the moment the tree is there (the window shows it when `isLoading` turns false).
let startedAt = clock.now
let vault: Vault
do { vault = try Vault.open(at: root) } catch {
    print("error: \(error)")
    exit(1)
}
let opened = clock.now
let location: IndexLocation = indexDirectory.map { .directory($0) } ?? .none
let session = VaultSession(vault: vault, indexLocation: location)
await session.start()
let treeShown = clock.now
record("start: open the vault", milliseconds(startedAt.duration(to: opened)), "ms")
record("start: scan and show the tree", milliseconds(opened.duration(to: treeShown)), "ms")
record("start: total until the tree is shown", milliseconds(startedAt.duration(to: treeShown)), "ms")
print("tree rows \(session.rows.count), isLoading \(session.isLoading)")
record("model memory with the tree", ProcessMemory.megabytes(ProcessMemory.footprint()), "MiB")
// For comparison: the scan of the folder alone (VaultKit), now that the file system cache is warm.
let scanStart = clock.now
_ = try? vault.scan()
record("scan of the folder alone (VaultKit, warm)", milliseconds(scanStart.duration(to: clock.now)), "ms")

if indexDirectory != nil {
    let indexStart = clock.now
    await session.waitForIndex()
    record("index ready after the tree (this run's index)", milliseconds(indexStart.duration(to: clock.now)), "ms")
    print("index state \(session.indexState)")
    record("model memory peak up to index ready", ProcessMemory.megabytes(ProcessMemory.peakFootprint()), "MiB")
    record("model memory right after index ready", ProcessMemory.megabytes(ProcessMemory.footprint()), "MiB")
    try await Task.sleep(for: .seconds(2))
    record("model memory idle, 2 s later", ProcessMemory.megabytes(ProcessMemory.footprint()), "MiB")
}

// Switching notes: small generated notes (every few hundred paths apart), alternating with the 1 MB note.
let paths = notePaths(of: session)
guard paths.contains("Bench/Large note.md"), paths.contains("Bench/Small note.md") else {
    print("error: run `index-bench <vault> --prepare` first (the notes of Bench/ are missing)")
    exit(1)
}
let ordinary = paths.filter { !$0.hasPrefix("Bench/") }
let stride = max(1, ordinary.count / 25)
let sample = Array(ordinary.enumerated().filter { $0.offset % stride == 0 }.map(\.element).prefix(25))
var small: [Double] = []
var large: [Double] = []
_ = await switchTo(sample[0], in: session)  // the first note is the cold one (code paths loaded once)
for (round, path) in sample.dropFirst().enumerated() {
    small.append(await switchTo(path, in: session))
    if round % 4 == 0 { large.append(await switchTo("Bench/Large note.md", in: session)) }
}
record("load a small note into the model (median of \(small.count))", median(small), "ms")
record("load a 1 MB note into the model (median of \(large.count))", median(large), "ms")
record("load a 1 MB note into the model (slowest)", large.max() ?? 0, "ms")
// The memory is read with the large note really open (the loop above may have ended on a small one).
_ = await switchTo("Bench/Large note.md", in: session)
record("model memory with the 1 MB note loaded", ProcessMemory.megabytes(ProcessMemory.footprint()), "MiB")
_ = await switchTo("Bench/Small note.md", in: session)
record("model memory at the end", ProcessMemory.megabytes(ProcessMemory.footprint()), "MiB")
session.stop()

if let tsvPath {
    let text = measurements.map { "\($0.name)\t\($0.value)\t\($0.unit)" }.joined(separator: "\n") + "\n"
    try Data(text.utf8).write(to: URL(fileURLWithPath: tsvPath))
}
exit(0)
