import Foundation

// Použití: swift run -c release webdav-probe [--compose cesta/compose.yml] [server ...]
// Servery: nextcloud apache nginx rclone (výchozí: všechny dosažitelné).
// Hesla se čtou z compose.yml (testovací hodnoty), v kódu nejsou.

setvbuf(stdout, nil, _IOLBF, 0)

var args = Array(CommandLine.arguments.dropFirst())
var composePath = "compose.yml"
if let i = args.firstIndex(of: "--compose"), i + 1 < args.count {
    composePath = args[i + 1]
    args.removeSubrange(i...(i + 1))
}
let compose = (try? String(contentsOfFile: composePath, encoding: .utf8)) ?? ""
func capture(_ pattern: String) -> String? {
    guard let re = try? NSRegularExpression(pattern: pattern),
          let m = re.firstMatch(in: compose, range: NSRange(compose.startIndex..., in: compose)),
          let r = Range(m.range(at: 1), in: compose) else { return nil }
    return String(compose[r])
}
let ncPass = capture("NEXTCLOUD_ADMIN_PASSWORD:\\s*(\\S+)")
let rcPass = capture("--pass\\s+(\\S+)")

struct Server { let name: String; let client: Client }
let all: [Server] = [
    Server(name: "nextcloud", client: Client(base: "http://localhost:8081/remote.php/dav/files/admin/", user: "admin", pass: ncPass)),
    Server(name: "apache", client: Client(base: "http://localhost:8082/", user: nil, pass: nil)),
    Server(name: "nginx", client: Client(base: "http://localhost:8083/", user: nil, pass: nil)),
    Server(name: "rclone", client: Client(base: "http://localhost:8084/", user: "test", pass: rcPass)),
]
let selected = args.isEmpty ? all : all.filter { args.contains($0.name) }

// Soubor 50 MB s deterministickými pseudonáhodnými daty.
let size = 50 * 1024 * 1024
let bigFile = FileManager.default.temporaryDirectory.appendingPathComponent("note62-probe-50mb.bin")
do {
    var data = Data(count: size)
    var x: UInt64 = 0x9E3779B97F4A7C15
    data.withUnsafeMutableBytes { buf in
        let w = buf.bindMemory(to: UInt64.self)
        for i in 0..<w.count { x ^= x << 13; x ^= x >> 7; x ^= x << 17; w[i] = x }
    }
    try data.write(to: bigFile)
}
defer { try? FileManager.default.removeItem(at: bigFile) }

var order: [String] = []                       // pořadí řádků
var table: [String: [String: String]] = [:]    // řádek → server → hodnota
var skipped: [String: String] = [:]

@MainActor func record(_ server: String, _ rows: [Row]) {
    for (k, v) in rows {
        if table[k] == nil { order.append(k); table[k] = [:] }
        table[k]![server] = v
    }
}

for s in selected {
    let dir = "note62-probe-\(UInt32.random(in: 0..<UInt32.max))"
    FileHandle.standardError.write(Data("== \(s.name) ==\n".utf8))
    do {
        let mk = try await s.client.request("MKCOL", dir)
        guard mk.status == 201 else { skipped[s.name] = "MKCOL \(mk.status)"; continue }
    } catch {
        skipped[s.name] = "nedostupný (\(error.localizedDescription))"
        continue
    }
    let p = Probe(c: s.client, dir: dir)
    let steps: [(String, () async throws -> [Row])] = [
        ("options", p.options), ("mkcol", p.mkcol), ("etagFile", p.etagFile), ("etagFolder", p.etagFolder),
        ("putConditional", p.putConditional), ("move", p.move), ("propfind", p.propfind),
        ("lastModified", p.lastModified), ("unicode", p.unicode),
        ("large", { try await p.large(file: bigFile, size: size) }),
    ]
    for (name, step) in steps {
        FileHandle.standardError.write(Data("  \(name)\n".utf8))
        do { record(s.name, try await step()) }
        catch { record(s.name, [("CHYBA \(name)", "\(error.localizedDescription)")]) }
    }
    _ = try? await s.client.request("DELETE", dir + "/")
}

// Výstup jako markdown tabulka.
let cols = selected.map(\.name).filter { skipped[$0] == nil }
print("| Ověření | " + cols.joined(separator: " | ") + " |")
print("| --- |" + cols.map { _ in " --- |" }.joined())
for k in order {
    let cells = cols.map { (table[k]?[$0] ?? "—").replacingOccurrences(of: "|", with: "\\|") }
    print("| \(k) | " + cells.joined(separator: " | ") + " |")
}
for (s, why) in skipped.sorted(by: { $0.key < $1.key }) { print("\nPřeskočeno: \(s): \(why)") }
