import Foundation

/// Reads a `kB` field (e.g. `VmHWM`, `VmRSS`) from /proc/self/status. Returns MiB.
func procStatusMiB(_ key: String) -> Double? {
    guard let text = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return nil }
    for line in text.split(separator: "\n") where line.hasPrefix(key + ":") {
        let digits = line.filter(\.isNumber)
        if let kb = Double(digits) { return kb / 1024 }
    }
    return nil
}

func report(_ label: String) {
    let hwm = procStatusMiB("VmHWM").map { String(format: "%.1f", $0) } ?? "n/a"
    let rss = procStatusMiB("VmRSS").map { String(format: "%.1f", $0) } ?? "n/a"
    print("[mem] \(label): VmRSS \(rss) MiB, peak (VmHWM) \(hwm) MiB")
}
