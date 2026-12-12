import Foundation
import Testing
import WebKit

@testable import PreviewKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

private let benchmarkEnabled = ProcessInfo.processInfo.environment["PREVIEWKIT_BENCH"] != nil

/// Typing into long notes: the time from the text in Swift to the finished DOM in the page (the 150 ms debounce
/// is not included). Runs only with `PREVIEWKIT_BENCH=1` (iOS Simulator: `TEST_RUNNER_PREVIEWKIT_BENCH=1`) and prints
/// one `BENCH:{json}` line per measurement; the numbers of docs/04 and the PR come from it.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PreviewBenchmark {
    // MARK: documents

    /// 1 MB of ordinary prose (the shape of the prototype benchmark, docs/adr/0002-nahled.md).
    static func prose(bytes: Int = 1_000_000) -> String {
        var text = ""
        var n = 0
        while text.utf8.count < bytes {
            if n % 25 == 0 { text += "## Kapitola \(n / 25)\n\n" }
            text +=
                "Odstavec \(n) s **tučným** a *kurzívním* textem, odkazem [[Servis kola]], kódem `x = \(n)` "
                + "a delší větou, aby měl odstavec rozumnou délku jako v běžné poznámce.\n\n"
            n += 1
        }
        return text
    }

    /// 1 MB of dense tasks: the notes of the sample vault one after another (as in the prototype), without
    /// diagrams, embeds and raw HTML. Falls back to generated task lists when the fixtures are not reachable.
    static func tasks(bytes: Int = 1_000_000) -> String {
        let vault = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/SampleVault")
        var bodies: [String] = []
        if let files = FileManager.default.enumerator(at: vault, includingPropertiesForKeys: nil) {
            for case let url as URL in files where url.pathExtension == "md" {
                guard var text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                text = Self.withoutFrontmatter(text)
                text = text.replacingOccurrences(
                    of: #"(?s)```(?:mermaid|plantuml).*?```"#, with: "", options: .regularExpression)
                text = text.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.contains("![[") }
                    .joined(separator: "\n")
                // raw HTML makes a note render as one piece (documented in docs/04); the fixtures that test it are left out
                if text.range(of: #"<[A-Za-z/!]"#, options: .regularExpression) != nil { continue }
                bodies.append(text)
            }
        }
        bodies.sort()
        if bodies.isEmpty {
            bodies = [
                (0..<40).map {
                    "- [ ] Úkol \($0) s **tučným** textem @2026-12-1\($0 % 10) !! 🔁 every week #tag [[Odkaz]] ^id\($0)\n"
                        + "  - [x] podúkol \($0) done:2026-12-01\n"
                }.joined()
            ]
        }
        var parts: [String] = []
        var size = 0
        while size < bytes {
            for body in bodies {
                parts.append(body)
                size += body.utf8.count + 2
                if size >= bytes { break }
            }
        }
        return parts.joined(separator: "\n\n")
    }

    /// 1 MB of very dense tasks (chips, priorities, repeats, tags, links, subtasks): about as many elements per
    /// byte as the prototype benchmark of the merged sample vault (~370 000 elements).
    static func denseTasks(bytes: Int = 1_000_000) -> String {
        var text = ""
        var n = 0
        while text.utf8.count < bytes {
            if n % 40 == 0 { text += "\n## Sprint \(n / 40)\n\n" }
            text +=
                "- [ ] **Úkol \(n)** s *textem* @2026-12-1\(n % 10) !! 🔁 every week #tag \(n) [[Odkaz]] `kód` ^id\(n)\n"
                + "  - [x] podúkol \(n) done:2026-12-0\(n % 9 + 1) #hotovo\n"
            n += 1
        }
        return text
    }

    static func withoutFrontmatter(_ text: String) -> String {
        guard text.hasPrefix("---\n") else { return text }
        let search = text.index(text.startIndex, offsetBy: 3)..<text.endIndex
        guard let end = text.range(of: "\n---\n", range: search) else { return text }
        return String(text[end.upperBound...])
    }

    // MARK: measuring

    private func stats(_ values: [Double]) -> [String: Double] {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return [:] }
        func quantile(_ fraction: Double) -> Double {
            sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))]
        }
        return [
            "n": Double(sorted.count), "median": quantile(0.5), "p95": quantile(0.95), "max": sorted.last!,
            "min": sorted.first!,
        ]
    }

    private func report(_ name: String, _ value: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: [name: value], options: [.sortedKeys]),
            let text = String(data: data, encoding: .utf8)
        else { return }
        print("BENCH:" + text)
        fflush(stdout)
    }

    typealias Edit = (inout [UInt16], Int) -> Void

    /// A text that is edited `iterations` times with `edit`; every update is measured.
    struct Series {
        var name: String
        var text: String
        var notePath: String
        var iterations: Int
        var edit: Edit
    }

    private func run(_ series: Series, on harness: PageHarness) async throws {
        var units = Array(series.text.utf16)
        var total: [Double] = []
        var page: [Double] = []
        var modes: [String: Int] = [:]
        var patches = 0
        for i in 0..<series.iterations {
            series.edit(&units, i)
            let report = try await harness.render(String(decoding: units, as: UTF16.self), note: series.notePath)
            total.append(report.totalMs)
            page.append(report.pageMs)
            modes[report.mode, default: 0] += 1
            if report.transport == .patch { patches += 1 }
        }
        let result: [String: Any] = [
            "totalMs": stats(total), "pageMs": stats(page), "modes": modes, "patchUpdates": patches,
            "bytes": series.text.utf8.count,
        ]
        report(series.name, result)
    }

    // typing a character in the middle of a paragraph is the typical edit
    private static let typed: Edit = { units, i in units.insert(UInt16(97 + i % 20), at: units.count / 2 + i) }
    // a new line splits a paragraph
    private static let newline: Edit = { units, i in
        units.insert(contentsOf: Array("\n\n".utf16), at: units.count / 2 + i * 3)
    }
    private static let deleted: Edit = { units, i in units.remove(at: units.count / 2 + i) }
    private static let atTop: Edit = { units, i in units.insert(UInt16(97 + i % 20), at: 40 + i) }
    private static let atEnd: Edit = { units, i in units.append(UInt16(97 + i % 20)) }
    // right after the "## " of a heading in the second half (the note is rendered whole, blocks are reused)
    private static let inHeading: Edit = { units, i in
        let marker = Array("\n## ".utf16)
        var search = units.count / 2
        while search + 4 < units.count, Array(units[search..<(search + 4)]) != marker { search += 1 }
        units.insert(UInt16(97 + i % 20), at: min(search + 5, units.count))
    }

    // MARK: benchmarks

    @Test(.enabled(if: benchmarkEnabled)) func typingIntoLongNotes() async throws {
        // without this App Nap throttles a window nobody looks at and skews the measurements
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "benchmark")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let harness = try PageHarness()
        defer { harness.cleanup() }
        await harness.controller.waitUntilReady()
        report("loadToReadyMs", ["value": harness.controller.loadDuration * 1000])
        harness.controller.environment = PreviewEnvironment(links: [
            "Servis kola": PreviewLinkTarget(path: "Servis kola.md")
        ])

        let small =
            "# Poznámka\n\nKrátký odstavec s **tučným** textem a [[Servis kola]].\n\n- [ ] úkol @2026-12-11 !!\n"
        let first = try await harness.render(small, note: "Small.md")
        report("firstRenderSmall", ["totalMs": first.totalMs, "pageMs": first.pageMs])
        let smallSeries = Series(
            name: "typingSmallNote", text: small, notePath: "Small.md", iterations: 40, edit: Self.typed)
        try await run(smallSeries, on: harness)

        let notes = [("Prose1MB", Self.prose()), ("Tasks1MB", Self.tasks()), ("DenseTasks1MB", Self.denseTasks())]
        for (label, text) in notes {
            let t0 = Date()
            let firstBig = try await harness.render(text, note: "\(label).md")
            report(
                "firstRender\(label)",
                [
                    "totalMs": firstBig.totalMs, "pageMs": firstBig.pageMs, "blocks": firstBig.blocks,
                    "elements": firstBig.elements, "wallMs": Date().timeIntervalSince(t0) * 1000,
                ])
            let note = "\(label).md"
            let series = [
                Series(name: "typing\(label)", text: text, notePath: note, iterations: 40, edit: Self.typed),
                Series(name: "newline\(label)", text: text, notePath: note, iterations: 15, edit: Self.newline),
                Series(name: "deleteChar\(label)", text: text, notePath: note, iterations: 15, edit: Self.deleted),
                Series(name: "typingAtTop\(label)", text: text, notePath: note, iterations: 15, edit: Self.atTop),
                Series(
                    name: "typingInHeading\(label)", text: text, notePath: note, iterations: 8, edit: Self.inHeading),
                Series(name: "typingAtTheEnd\(label)", text: text, notePath: note, iterations: 15, edit: Self.atEnd),
            ]
            for one in series { try await run(one, on: harness) }
        }
        let page = try await harness.controller.callJS("return window.note62.info()") as? [String: Any] ?? [:]
        report("pageInfo", page)
        print("BENCH DONE")
    }
}
