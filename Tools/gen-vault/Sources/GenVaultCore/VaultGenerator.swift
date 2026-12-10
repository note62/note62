import Foundation

/// Výsledek generování: počty a hash celého stromu (cesty + obsah v pevném pořadí).
public struct GenerationResult: Sendable, Equatable {
    public var noteCount = 0
    public var attachmentCount = 0
    public var taskCount = 0
    public var linkCount = 0
    /// Odkazy na neexistující poznámku.
    public var unresolvedLinkCount = 0
    /// Odkazy na existující poznámku s neexistujícím nadpisem nebo blokem (záměrně vložené).
    public var unresolvedFragmentCount = 0
    public var treeHash: UInt64 = 0

    public var treeHashString: String { String(treeHash, radix: 16).leftPadded(to: 16) }
}

extension String {
    fileprivate func leftPadded(to width: Int) -> String {
        String(repeating: "0", count: max(0, width - count)) + self
    }

    fileprivate var capitalizedFirst: String {
        guard let first else { return self }
        return first.uppercased() + dropFirst()
    }
}

/// Generátor testovacího vaultu. Výstup je čistá funkce `(count, seed)`.
public enum VaultGenerator {
    /// Pevné "dnes" generátoru, aby výstup nezávisel na hodinách. Shodné s daty v `Fixtures/SampleVault`.
    static let today = Day(year: 2026, month: 12, day: 10)

    /// Vygeneruje vault a každý soubor předá `emit` (relativní cesta, obsah). Pořadí je deterministické.
    public static func generate(
        count: Int,
        seed: UInt64,
        emit: (String, Data) throws -> Void
    ) rethrows -> GenerationResult {
        var builder = Builder(count: max(0, count), seed: seed)
        return try builder.run(emit: emit)
    }
}

private enum Kind {
    case regular
    case daily(Day)
}

private struct Plan {
    var folder: String  // "" = kořen
    var fileName: String  // bez .md
    var title: String
    var group: String  // nejvyšší úroveň pro lokalitu odkazů
    var aliases: [String]
    var kind: Kind
    var hasTasksSection = false
    var hasLinksSection = false
    var hasBlock = false

    /// Nadpisy, které poznámka skutečně obsahuje (kromě H1 s názvem).
    var headings: [String] {
        var result = ["Souhrn"]
        if hasTasksSection { result.append("Další kroky") }
        if hasLinksSection { result.append("Odkazy") }
        return result
    }

    var path: String { (folder.isEmpty ? "" : folder + "/") + fileName + ".md" }
}

private struct Builder {
    let count: Int
    var rng: SplitMix64
    var plans: [Plan] = []
    var regularIndices: [Int] = []
    var byGroup: [String: [Int]] = [:]
    var dailyIndices: [Int] = []
    var attachmentsByFolder: [String: [String]] = [:]
    var attachmentFiles: [(path: String, data: Data)] = []
    var result = GenerationResult()

    init(count: Int, seed: UInt64) {
        self.count = count
        rng = SplitMix64(seed: seed)
    }

    // MARK: Plán

    mutating func run(emit: (String, Data) throws -> Void) rethrows -> GenerationResult {
        makePlans()
        makeAttachments()
        var hash = FNV1a()
        func out(_ path: String, _ data: Data) throws {
            try emit(path, data)
            hash.add(path.utf8)
            hash.add([0])
            hash.add(data)
            hash.add([0])
        }
        for index in plans.indices {
            let text = content(of: index)
            try out(plans[index].path, Data(text.utf8))
            result.noteCount += 1
        }
        for file in attachmentFiles {
            try out(file.path, file.data)
            result.attachmentCount += 1
        }
        result.treeHash = hash.value
        return result
    }

    mutating func makePlans() {
        let dailyCount = count * 8 / 100
        let regularCount = count - dailyCount

        var titles = Set<String>()
        var titleList: [String] = []
        var paths = Set<String>()

        // Složky pro běžné poznámky (vážené), pak přiřazení poznámek.
        let projectCount = max(1, regularCount * 45 / 100 / 70)
        var projects: [String] = []
        for i in 0..<projectCount {
            let base = Words.projectNames[i % Words.projectNames.count]
            projects.append(i < Words.projectNames.count ? base : "\(base) \(i / Words.projectNames.count + 1)")
        }

        for _ in 0..<regularCount {
            let roll = rng.int(100)
            let folder: String
            let group: String
            switch roll {
            case 0..<45:
                let project = rng.pick(projects)
                group = "Projects/" + project
                folder = rng.chance(30) ? group + "/" + rng.pick(Words.subfolders) : group
            case 45..<65:
                group = "Areas"
                folder = "Areas/" + rng.pick(Words.areas)
            case 65..<85:
                group = "Resources"
                folder = "Resources/" + rng.pick(Words.resources)
            case 85..<95:
                group = "Archive"
                folder = "Archive/\(rng.int(2021...2025))"
            default:
                group = "Inbox"
                folder = "Inbox"
            }

            var title = makeTitle(taken: titles)
            // Záměrně ~3 % duplicitních názvů v jiných složkách (nejednoznačné odkazy).
            if !titleList.isEmpty, rng.chance(3) {
                let candidate = rng.pick(titleList)
                if !paths.contains((folder + "/" + candidate + ".md").lowercased()) { title = candidate }
            }
            var path = (folder + "/" + title + ".md").lowercased()
            var counter = 2
            let original = title
            while paths.contains(path) {
                title = "\(original) \(counter)"
                path = (folder + "/" + title + ".md").lowercased()
                counter += 1
            }
            paths.insert(path)
            if titles.insert(title.lowercased()).inserted { titleList.append(title) }

            var aliases: [String] = []
            if rng.chance(8) {
                aliases.append("\(title.split(separator: " ")[0]) (zkr. \(plans.count))")
            }
            byGroup[group, default: []].append(plans.count)
            regularIndices.append(plans.count)
            var plan = Plan(
                folder: folder, fileName: title, title: title, group: group, aliases: aliases, kind: .regular)
            plan.hasTasksSection = rng.chance(55)
            plan.hasLinksSection = rng.chance(70)
            plan.hasBlock = rng.chance(25)
            plans.append(plan)
        }

        for k in 0..<dailyCount {
            let day = Day(ordinal: Self.todayOrdinal - (dailyCount - 1 - k))
            dailyIndices.append(plans.count)
            plans.append(
                Plan(
                    folder: "Daily/\(day.year)", fileName: day.iso, title: day.iso, group: "Daily", aliases: [],
                    kind: .daily(day)))
        }
    }

    static let todayOrdinal = VaultGenerator.today.ordinal

    mutating func makeTitle(taken: Set<String>) -> String {
        for _ in 0..<6 {
            let head = rng.pick(Words.titleHeads)
            let title: String
            switch rng.int(100) {
            case 0..<40: title = "\(head) \(rng.pick(Words.titleTails))"
            case 40..<55: title = "\(head) \(rng.pick(Words.titleAdjectives))"
            default: title = "\(head) \(rng.pick(Words.titleTails)) \(rng.int(2019...2026))"
            }
            if !taken.contains(title.lowercased()) { return title }
        }
        return "\(rng.pick(Words.titleHeads)) \(rng.pick(Words.titleTails)) \(rng.int(2...999))"
    }

    mutating func makeAttachments() {
        var folders: [String] = []
        var seen = Set<String>()
        for index in regularIndices where seen.insert(plans[index].folder).inserted {
            folders.append(plans[index].folder)
        }
        var serial = 0
        for folder in folders where rng.chance(20) {
            for _ in 0..<rng.int(1...2) {
                serial += 1
                let day = VaultGenerator.today.adding(days: -rng.int(0...400))
                let stamp = "\(day.iso)-\(pad(rng.int(8...20)))\(pad(rng.int(0...59)))"
                let noun = rng.pick(Words.nouns).capitalizedFirst
                let base = "\(noun)\(serial)"
                let name: String
                let data: Data
                switch rng.int(10) {
                case 0..<6:
                    name = "\(base)-\(stamp).png"
                    data = Attachments.png(
                        color: RGB(red: UInt8(rng.int(256)), green: UInt8(rng.int(256)), blue: UInt8(rng.int(256))))
                case 6..<8:
                    name = "\(base)-\(stamp).svg"
                    data = Attachments.svg(color: ["#3b82f6", "#10b981", "#f59e0b", "#ef4444"][rng.int(4)])
                default:
                    name = "\(base)-\(stamp).pdf"
                    data = Attachments.pdf(text: "Dokument \(serial)")
                }
                attachmentsByFolder[folder, default: []].append(name)
                attachmentFiles.append((folder + "/attachments/" + name, data))
            }
        }
    }

    // MARK: Obsah

    mutating func content(of index: Int) -> String {
        switch plans[index].kind {
        case .daily(let day): return dailyContent(index: index, day: day)
        case .regular: return regularContent(index: index)
        }
    }

    /// Optional YAML front matter; draws from `rng` in a fixed order (determinism).
    fileprivate mutating func appendFrontMatter(for plan: Plan, to lines: inout [String]) {
        if rng.chance(60) {
            lines.append("---")
            lines.append("type: \(rng.pick(Words.types))")
            lines.append("status: \(rng.pick(Words.statuses))")
            if rng.chance(70) { lines.append("tags: [\(randomTags(count: rng.int(1...3)).joined(separator: ", "))]") }
            if !plan.aliases.isEmpty { lines.append("aliases: [\(plan.aliases.joined(separator: ", "))]") }
            if rng.chance(3) { lines.append("title: \(plan.title) (přepsaný název)") }
            if rng.chance(2) { lines.append("cssclasses: [wide]") }
            lines.append("created: \(VaultGenerator.today.adding(days: -rng.int(0...700)).iso)")
            lines.append("---")
            lines.append("")
        }
    }

    /// Optional callout, table, code block and inline extras; draws from `rng` in a fixed order.
    fileprivate mutating func appendRichBlocks(to lines: inout [String]) {
        if rng.chance(15) {
            let type = rng.pick(Words.calloutTypes)
            let fold = rng.pick(["", "-", "+"])
            lines.append("> [!\(type)]\(fold) \(rng.pick(Words.headings))")
            lines.append("> \(sentence())")
            lines.append("")
        }
        if rng.chance(10) {
            lines.append("| Položka | Stav | Termín |")
            lines.append("| --- | --- | --- |")
            for _ in 0..<rng.int(2...4) {
                let due = VaultGenerator.today.adding(days: rng.int(-30...90)).iso
                lines.append("| \(rng.pick(Words.nouns).capitalizedFirst) | \(rng.pick(Words.statuses)) | \(due) |")
            }
            lines.append("")
        }
        if rng.chance(8) {
            lines.append("```swift")
            lines.append("let hodnota = \(rng.int(1...99))  // # není tag")
            lines.append("```")
            lines.append("")
        }
        if rng.chance(3) {
            lines.append("Rovnice $E = mc^2$ a ==zvýrazněný text==. %% skrytý komentář %%")
            lines.append("")
        }
    }

    mutating func regularContent(index: Int) -> String {
        let plan = plans[index]
        var lines: [String] = []
        var blockCounter = plan.hasBlock ? 1 : 0

        appendFrontMatter(for: plan, to: &lines)

        lines.append("# \(plan.title)")
        lines.append("")
        if rng.chance(40) {
            lines.append("Štítky: " + randomInlineTags(count: rng.int(1...3)).joined(separator: " "))
            lines.append("")
        }
        lines.append(paragraph(from: index, links: rng.int(0...2)))
        lines.append("")
        lines.append("## Souhrn")
        lines.append("")
        var summary = paragraph(from: index, links: rng.int(1...3))
        if plan.hasBlock { summary += " ^blok1" }
        lines.append(summary)
        lines.append("")

        appendRichBlocks(to: &lines)
        if let files = attachmentsByFolder[plan.folder], rng.chance(60) {
            let file = rng.pick(files)
            if file.hasSuffix(".pdf") {
                lines.append("![[\(file)#page=1]]")
            } else if rng.chance(50) {
                lines.append("![[\(file)|\(rng.pick([120, 200, 300]))]]")
            } else {
                lines.append("![[\(file)]]")
            }
            lines.append("")
        }
        if rng.chance(2), let target = pickTarget(from: index) {
            lines.append("![[\(plans[target].title)]]")
            lines.append("")
        }

        let taskCount = plan.hasTasksSection ? rng.int(1...5) : 0
        if taskCount > 0 {
            lines.append("## Další kroky")
            lines.append("")
            let base = VaultGenerator.today.adding(days: rng.int(-45...60))
            for _ in 0..<taskCount { lines += taskBlock(base: base, blockCounter: &blockCounter) }
            lines.append("")
        }

        if plan.hasLinksSection {
            lines.append("## Odkazy")
            lines.append("")
            for _ in 0..<rng.int(1...4) { lines.append("- " + link(from: index)) }
            lines.append("")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    mutating func dailyContent(index: Int, day: Day) -> String {
        var lines = ["---", "type: daily", "tags: [denni]", "---", "", "# \(day.iso)", ""]
        if let previous = dailyIndices.firstIndex(of: index), previous > 0 {
            result.linkCount += 1
            lines.append("Včera: [[\(day.adding(days: -1).iso)]]")
            lines.append("")
        }
        lines.append("## Plán")
        lines.append("")
        var blockCounter = 0
        for _ in 0..<rng.int(1...4) { lines += taskBlock(base: day, blockCounter: &blockCounter) }
        lines.append("")
        lines.append("## Zápisky")
        lines.append("")
        lines.append(paragraph(from: index, links: rng.int(1...3)))
        lines.append("")
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Text

    mutating func sentence() -> String {
        "\(rng.pick(Words.openers)) \(rng.pick(Words.actions))."
    }

    mutating func paragraph(from index: Int, links: Int) -> String {
        var parts: [String] = []
        for _ in 0..<rng.int(2...4) { parts.append(sentence()) }
        for _ in 0..<links {
            parts.insert("Viz \(link(from: index)).", at: rng.int(0...parts.count))
        }
        return parts.joined(separator: " ")
    }

    mutating func randomTags(count: Int) -> [String] {
        var tags: [String] = []
        for _ in 0..<count {
            let tag = rng.chance(25) ? "\(rng.pick(Words.tagAreas))/\(rng.pick(Words.tagSubs))" : rng.pick(Words.tags)
            if !tags.contains(tag) { tags.append(tag) }
        }
        return tags
    }

    mutating func randomInlineTags(count: Int) -> [String] { randomTags(count: count).map { "#" + $0 } }

    // MARK: Odkazy

    mutating func pickTarget(from index: Int) -> Int? {
        guard regularIndices.count > 1 else { return nil }
        let group = plans[index].group
        for _ in 0..<4 {
            let pool: [Int]
            if rng.chance(60), let local = byGroup[group], local.count > 1 {
                pool = local
            } else {
                pool = regularIndices
            }
            let target = rng.pick(pool)
            if target != index { return target }
        }
        return nil
    }

    mutating func link(from index: Int) -> String {
        result.linkCount += 1
        if rng.chance(10) || pickTargetIsEmpty {
            result.unresolvedLinkCount += 1
            let missing =
                "\(rng.pick(Words.missingPrefixes)) \(rng.pick(Words.titleHeads).lowercased()) \(rng.pick(Words.titleTails))"
            return rng.chance(70) ? "[[\(missing)]]" : "[[\(missing)|\(rng.pick(Words.nouns))]]"
        }
        guard let target = pickTarget(from: index) else {
            result.unresolvedLinkCount += 1
            return "[[\(rng.pick(Words.missingPrefixes)) téma]]"
        }
        let title = plans[target].title
        switch rng.int(100) {
        case 0..<55: return "[[\(title)]]"
        case 55..<66: return "[[\(title)|\(rng.pick(Words.nouns))]]"
        case 66..<74: return "[[\(title)#\(rng.pick(plans[target].headings))]]"
        case 74..<76:
            result.unresolvedFragmentCount += 1
            return "[[\(title)#Neexistující nadpis]]"
        case 76..<80: return plans[target].hasBlock ? "[[\(title)#^blok1]]" : "[[\(title)]]"
        case 80..<81:
            result.unresolvedFragmentCount += 1
            return "[[\(title)#^neexistuje]]"
        case 81..<89: return "[[\(plans[target].folder)/\(title)]]"
        default:
            let relative = relativePath(from: plans[index].folder, to: plans[target].path)
            let encoded = relative.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? relative
            return "[\(title)](\(encoded))"
        }
    }

    private var pickTargetIsEmpty: Bool { regularIndices.count < 2 }

    func relativePath(from folder: String, to path: String) -> String {
        let from = folder.split(separator: "/").map(String.init)
        let to = path.split(separator: "/").map(String.init)
        var common = 0
        while common < from.count, common < to.count - 1, from[common] == to[common] { common += 1 }
        let ups = Array(repeating: "..", count: from.count - common)
        return (ups + to[common...]).joined(separator: "/")
    }

    // MARK: Úkoly

    mutating func taskBlock(base: Day, blockCounter: inout Int) -> [String] {
        var lines: [String] = []
        let subtaskCount = rng.chance(12) ? rng.int(1...3) : 0
        lines.append(taskLine(base: base, indent: "", blockCounter: &blockCounter))
        if rng.chance(8) { lines.append("  - \(sentence())") }
        for _ in 0..<subtaskCount {
            lines.append(taskLine(base: base, indent: rng.chance(80) ? "  " : "    ", blockCounter: &blockCounter))
        }
        return lines
    }

    mutating func taskLine(base: Day, indent: String, blockCounter: inout Int) -> String {
        result.taskCount += 1
        let bullet = rng.chance(85) ? "-" : rng.pick(["*", "+", "1."])
        let stateRoll = rng.int(100)
        let state: String
        switch stateRoll {
        case 0..<58: state = " "
        case 58..<66: state = "@"
        case 66..<91: state = rng.chance(90) ? "x" : "X"
        default: state = "-"
        }

        var text = rng.pick(Words.actions).capitalizedFirst
        if rng.chance(3) {
            text = rng.pick(["Napsat @petrovi", "Hurá!", "Poslat na jana.novaka@example.com", "Zavolat @ve čtvrtek"])
        }

        var tokens: [String] = []
        let recurring = rng.chance(8)
        if recurring || rng.chance(50) {
            var due = "@" + base.adding(days: rng.int(-10...20)).iso
            if rng.chance(25) { due += " \(pad(rng.int(7...20))):\(rng.pick(["00", "15", "30", "45"]))" }
            tokens.append(due)
        }
        if rng.chance(15) { tokens.append(String(repeating: "!", count: rng.int(1...3))) }
        if recurring {
            tokens.append(
                rng.pick([
                    "every day", "every week", "every 2 weeks", "every month", "every year", "every mon,thu",
                    "every 3 days",
                ]))
        }
        if rng.chance(20) { tokens.append("#" + rng.pick(Words.tags)) }
        if state == "x" || state == "X" {
            if rng.chance(85) { tokens.append("done:" + base.adding(days: rng.int(-20...0)).iso) }
        }
        if rng.chance(20) { tokens = tokens.reversed() }

        var line = "\(indent)\(bullet) [\(state)] \(text)"
        if !tokens.isEmpty { line += " " + tokens.joined(separator: " ") }
        if rng.chance(3) {
            blockCounter += 1
            line += " ^t\(blockCounter)"
        }
        return line
    }
}
