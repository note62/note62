import Foundation
import GRDB
import Hummingbird

// Usage: note62-linux-proto index|serve <vault> [--db path] [--port N]
let args = Array(CommandLine.arguments.dropFirst())
if args.count == 2, args[0] == "parse" {
    // Test helper: prints title and headings of one note (used by the workflow to check CRLF handling).
    let text = try String(contentsOfFile: args[1], encoding: .utf8)
    let p = VaultIndex.parse(text, fallbackTitle: "FALLBACK")
    print("title: \(p.title)")
    for h in p.headings { print("heading: \(h.level) line \(h.line) \(h.text)") }
    exit(0)
}
guard args.count >= 2, ["index", "serve"].contains(args[0]) else {
    print("usage: note62-linux-proto index|serve <vault> [--db path] [--port N] | parse <file>")
    exit(2)
}
func option(_ name: String, default d: String) -> String {
    if let i = args.firstIndex(of: name), i + 1 < args.count { return args[i + 1] }
    return d
}
let vaultPath = URL(fileURLWithPath: args[1]).standardizedFileURL.path
let dbPath = option("--db", default: "/tmp/note62-index.sqlite")
let port = Int(option("--port", default: "8080")) ?? 8080

let index = try VaultIndex(root: URL(fileURLWithPath: vaultPath), dbPath: dbPath)
print("[check] \(try index.selfCheck())")
report("start")

let t0 = ContinuousClock.now
let n = try index.indexAll()
let dt = ContinuousClock.now - t0
let secs = Double(dt.components.seconds) + Double(dt.components.attoseconds) / 1e18
print(String(format: "[index] %d notes in %.2f s (%.0f notes/s), rows in db: %d", n, secs, Double(n) / secs, try index.count()))
report("after index")

if args[0] == "index" { exit(0) }

#if canImport(Glibc)
let watcher = try InotifyWatcher(root: vaultPath) { events in
    var changed: [String] = []
    var seen = Set<String>()
    func flush() {
        guard !changed.isEmpty else { return }
        do { try index.reindex(paths: changed) } catch { print("[watch] error: \(error)") }
        print("[watch] reindexed \(changed.count) path(s)")
        changed = []
        seen = []
    }
    for event in events {
        switch event {
        case .changed(let path):
            if seen.insert(path).inserted { changed.append(path) }
        case .removedTree(let path):
            flush()
            do { try index.removeTree(path: path) } catch { print("[watch] error \(path): \(error)") }
            print("[watch] removed tree \(path)")
        case .overflow:
            flush()
            print("[watch] inotify queue overflow, comparing vault with index")
            do {
                let r = try index.fullSync()
                print("[watch] resync: added \(r.added), removed \(r.removed), updated \(r.updated)")
            } catch { print("[watch] resync error: \(error)") }
        }
    }
    flush()
}
watcher.start()
print("[watch] inotify watches: \(watcher.watchCount)")
#endif

let router = Router()
router.get("/search") { request, _ -> Response in
    let q = request.uri.queryParameters.get("q") ?? ""
    let data = try JSONEncoder().encode(try index.search(q))
    return Response(
        status: .ok, headers: [.contentType: "application/json; charset=utf-8"],
        body: .init(byteBuffer: .init(data: data)))
}
router.get("/count") { _, _ in "\(try index.count())\n" }
router.get("/health") { _, _ in "ok\n" }

let app = Application(router: router, configuration: .init(address: .hostname("0.0.0.0", port: port)))
print("[http] listening on :\(port)")
try await app.runService()
