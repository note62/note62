import Foundation
import Testing

@testable import TasksKit

// MARK: A minimal iCalendar parser, only for checking the structure of the output

private struct ICalProperty {
    var name: String
    var parameters: [String: String]
    var value: String
}

private final class ICalNode {
    var name: String
    var properties: [ICalProperty] = []
    var children: [ICalNode] = []

    init(name: String) { self.name = name }

    func value(_ name: String) -> String? { properties.first { $0.name == name }?.value }
    func property(_ name: String) -> ICalProperty? { properties.first { $0.name == name } }
    func nodes(named name: String) -> [ICalNode] { children.filter { $0.name == name } }
}

/// Checks the physical form (CRLF only, at most 75 octets, no empty line) and returns the unfolded lines.
private func unfoldedLines(_ text: String) -> [String]? {
    guard text.hasSuffix("\r\n") else { return nil }
    let bytes = Array(text.utf8)
    // Every LF belongs to a CRLF and every CR to a CRLF.
    for (index, byte) in bytes.enumerated() {
        if byte == 0x0A, index == 0 || bytes[index - 1] != 0x0D { return nil }
        if byte == 0x0D, index + 1 >= bytes.count || bytes[index + 1] != 0x0A { return nil }
    }
    var physical = text.components(separatedBy: "\r\n")
    physical.removeLast()
    var logical: [String] = []
    for line in physical {
        if line.utf8.count > 75 || line.isEmpty { return nil }
        if line.hasPrefix(" ") {
            guard !logical.isEmpty else { return nil }
            logical[logical.count - 1] += String(line.dropFirst())
        } else {
            logical.append(line)
        }
    }
    return logical
}

/// `NAME;PARAM=value:value`
private func parseProperty(_ line: String) -> ICalProperty? {
    guard let colon = line.firstIndex(of: ":") else { return nil }
    var head = line[..<colon].split(separator: ";", omittingEmptySubsequences: false).map(String.init)
    let name = head.removeFirst()
    var parameters: [String: String] = [:]
    for item in head {
        guard let equals = item.firstIndex(of: "=") else { return nil }
        parameters[String(item[..<equals])] = String(item[item.index(after: equals)...])
    }
    return ICalProperty(name: name, parameters: parameters, value: String(line[line.index(after: colon)...]))
}

private func parseICal(_ text: String) -> ICalNode? {
    guard let logical = unfoldedLines(text) else { return nil }
    var stack: [ICalNode] = []
    var root: ICalNode?
    for line in logical {
        if line.hasPrefix("BEGIN:") {
            let node = ICalNode(name: String(line.dropFirst(6)))
            if let parent = stack.last {
                parent.children.append(node)
            } else if root == nil {
                root = node
            } else {
                return nil
            }
            stack.append(node)
        } else if line.hasPrefix("END:") {
            guard let top = stack.popLast(), top.name == String(line.dropFirst(4)) else { return nil }
        } else {
            guard let node = stack.last, let property = parseProperty(line) else { return nil }
            node.properties.append(property)
        }
    }
    return stack.isEmpty ? root : nil
}

/// Reverses `ICalWriter.escapeText`.
private func unescape(_ text: String) -> String {
    var result = ""
    var escaped = false
    for character in text {
        if escaped {
            result.append(character == "n" || character == "N" ? "\n" : character)
            escaped = false
        } else if character == "\\" {
            escaped = true
        } else {
            result.append(character)
        }
    }
    return result
}

// MARK: Helpers

private let prague = TimeZone(identifier: "Europe/Prague")!
private let stampDate = Date(timeIntervalSince1970: 1_796_990_400)  // 2026-12-11T12:00:00Z
private let vaultID = UUID(uuidString: "0A1B2C3D-4E5F-4A6B-8C7D-9E0F1A2B3C4D")!

private func task(
    _ line: String, id: String, path: String = "Work/Plan.md", noteID: String? = "plan-1"
) -> ICalTask {
    ICalTask(id: id, noteID: noteID, entry: TaskEntry(notePath: path, task: TaskItem.parse(line: line)!))
}

private func configuration(
    variant: ICalVariant = .event, timeZone: TimeZone = prague, folder: String? = nil, tag: String? = nil,
    alarm: Int? = nil, completedDays: Int? = nil, minutes: Int = 15, tags: [String] = [],
    excludeTags: [String] = []
) -> ICalConfiguration {
    ICalConfiguration(
        vaultID: vaultID, timeZone: timeZone, variant: variant, folder: folder, tag: tag, eventMinutes: minutes,
        alarmMinutesBefore: alarm, includeCompletedDays: completedDays, tags: tags, excludeTags: excludeTags)
}

private func export(_ tasks: [ICalTask], _ configuration: ICalConfiguration) -> ICalNode {
    let text = ICalExport.generate(tasks, configuration: configuration, generatedAt: stampDate)
    guard let root = parseICal(text) else {
        Issue.record("output is not valid iCalendar:\n\(text)")
        return ICalNode(name: "INVALID")
    }
    return root
}

private func uids(_ root: ICalNode) -> [String] {
    (root.nodes(named: "VEVENT") + root.nodes(named: "VTODO")).compactMap { $0.value("UID") }
}

// MARK: Escaping and folding

@Test func escapesTextValues() {
    #expect(ICalWriter.escapeText("a,b;c\\d") == "a\\,b\\;c\\\\d")
    #expect(ICalWriter.escapeText("one\ntwo\r\nthree\rfour") == "one\\ntwo\\nthree\\nfour")
    #expect(ICalWriter.escapeText("x\u{0}y\u{7}z\tw") == "xyz\tw")
}

@Test func percentEncodesLinkParts() {
    #expect(ICalWriter.percentEncode("Work/Plán č.1 & co") == "Work%2FPl%C3%A1n%20%C4%8D.1%20%26%20co")
}

@Test func shortLineIsNotFolded() {
    let line = "SUMMARY:" + String(repeating: "a", count: 67)
    #expect(line.utf8.count == 75)
    #expect(ICalWriter.fold(line) == line)
}

@Test func longAsciiLineFoldsAt75Octets() {
    let line = "SUMMARY:" + String(repeating: "a", count: 200)
    let folded = ICalWriter.fold(line)
    let parts = folded.components(separatedBy: "\r\n")
    #expect(parts.allSatisfy { $0.utf8.count <= 75 })
    #expect(parts[0].utf8.count == 75)
    #expect(parts.dropFirst().allSatisfy { $0.hasPrefix(" ") })
    #expect(parts.dropFirst().dropLast().allSatisfy { $0.utf8.count == 75 })
    #expect(parts.enumerated().map { $0.offset == 0 ? $0.element : String($0.element.dropFirst()) }.joined() == line)
}

@Test func foldingNeverSplitsUTF8Sequences() {
    // 2-, 3- and 4-byte characters shifted over every possible boundary.
    for prefix in 0..<8 {
        for sample in ["š", "€", "😀", "ř𝄞"] {
            let line = String(repeating: "x", count: prefix) + String(repeating: sample, count: 60)
            let folded = ICalWriter.fold(line)
            let parts = folded.components(separatedBy: "\r\n")
            #expect(parts.allSatisfy { $0.utf8.count <= 75 })
            let unfolded = parts.enumerated().map { $0.offset == 0 ? $0.element : String($0.element.dropFirst()) }
            #expect(unfolded.joined() == line)
        }
    }
}

@Test func longUnicodeSummaryRoundTrips() {
    let text = "Příliš žluťoučký kůň úpěl ďábelské ódy, " + String(repeating: "ěščřžýáíé 😀 ", count: 15)
    let root = export([task("- [ ] \(text) @2026-12-12", id: "n1")], configuration())
    let summary = root.nodes(named: "VEVENT").first?.value("SUMMARY").map(unescape)
    #expect(summary == text.trimmingCharacters(in: .whitespaces))
}

// MARK: Structure

@Test func calendarHeader() {
    let root = export([], configuration())
    #expect(root.name == "VCALENDAR")
    #expect(root.value("VERSION") == "2.0")
    #expect(root.value("PRODID") != nil)
    // A subscribed calendar is not a scheduling message: no METHOD (RFC 5546 needs it only for iTIP).
    #expect(root.value("METHOD") == nil)
    #expect(root.value("X-WR-CALNAME") == "Note62")
    #expect(root.value("X-WR-TIMEZONE") == "Europe/Prague")
    #expect(root.children.isEmpty)
}

@Test func timedTaskBecomesEventWithEnd() throws {
    let root = export([task("- [ ] Zavolat do servisu @2026-12-11 09:30 !!", id: "n1")], configuration())
    let event = try #require(root.nodes(named: "VEVENT").first)
    #expect(event.value("UID") == "n1@note62d")
    #expect(event.value("DTSTAMP") == "20261211T120000Z")
    #expect(event.property("DTSTART")?.parameters["TZID"] == "Europe/Prague")
    #expect(event.value("DTSTART") == "20261211T093000")
    #expect(event.value("DTEND") == nil)
    #expect(event.value("DURATION") == "PT15M")
    #expect(event.value("SUMMARY") == "Zavolat do servisu !!")
    #expect(event.value("PRIORITY") == "5")
}

@Test func eventLengthIsConfigurableAndCrossesMidnight() throws {
    let root = export([task("- [ ] Pozdní @2026-12-31 23:50", id: "n1")], configuration(minutes: 30))
    let event = try #require(root.nodes(named: "VEVENT").first)
    #expect(event.value("DTSTART") == "20261231T235000")
    #expect(event.value("DTEND") == nil)
    #expect(event.value("DURATION") == "PT30M")
}

@Test func allDayTaskUsesDateValues() throws {
    let root = export([task("- [ ] Odevzdat přiznání @2026-12-31", id: "n1")], configuration())
    let event = try #require(root.nodes(named: "VEVENT").first)
    #expect(event.property("DTSTART")?.parameters == ["VALUE": "DATE"])
    #expect(event.value("DTSTART") == "20261231")
    #expect(event.value("DTEND") == "20270101")
    // An all-day feed needs no VTIMEZONE and gets no alarm.
    #expect(root.nodes(named: "VTIMEZONE").isEmpty)
    let alarmed = export([task("- [ ] Celý den @2026-12-31", id: "n1")], configuration(alarm: 10))
    #expect(alarmed.nodes(named: "VEVENT").first?.children.isEmpty == true)
}

@Test func linkDescriptionCategoriesAndUID() throws {
    let root = export(
        [task("- [ ] Promazat řetěz @2026-12-13 every week #kolo #servis !!!", id: "a/b c", path: "Sport/Kolo 🚲.md")],
        configuration())
    let event = try #require(root.nodes(named: "VEVENT").first)
    #expect(event.value("UID") == "a/b c@note62d")
    #expect(event.value("CATEGORIES") == "kolo,servis")
    #expect(event.value("PRIORITY") == "1")
    let link = "note62://open?vault=0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d&note=plan-1"
    #expect(event.value("URL") == link)
    #expect(unescape(event.value("DESCRIPTION") ?? "") == "Sport/Kolo 🚲.md\n" + link)
}

@Test func todoCarriesTheSameLinkAsUrl() throws {
    let root = export(
        [task("- [ ] Zavolat @2026-12-12", id: "n1", path: "Sport/Kolo 🚲.md")], configuration(variant: .todo))
    let todo = try #require(root.nodes(named: "VTODO").first)
    let link = "note62://open?vault=0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d&note=plan-1"
    #expect(todo.value("URL") == link)
    #expect(unescape(todo.value("DESCRIPTION") ?? "") == "Sport/Kolo 🚲.md\n" + link)
}

@Test func linkEncodesReservedCharactersOfTheNoteID() throws {
    let root = export(
        [task("- [ ] Zavolat @2026-12-12", id: "n1", path: "A.md", noteID: "A & B/Plán #1 (50%)?")], configuration())
    let event = try #require(root.nodes(named: "VEVENT").first)
    let url = try #require(event.value("URL"))
    let id = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
    #expect(url == "note62://open?vault=\(id)&note=A%20%26%20B%2FPl%C3%A1n%20%231%20%2850%25%29%3F")
    #expect(url.unicodeScalars.allSatisfy { $0.isASCII })
}

/// The link names the note by its stable ID, not by the path (#1030): a renamed or moved note keeps its link.
@Test func linkCarriesTheVaultIDAndTheNoteIDInBothVariants() throws {
    for variant in [ICalVariant.event, .todo] {
        let before = export(
            [task("- [ ] Zavolat @2026-12-12", id: "n1", path: "Sport/Kolo.md")], configuration(variant: variant))
        let after = export(
            [task("- [ ] Zavolat @2026-12-12", id: "n1", path: "Archiv/Jízdy/Kolo 2027.md")],
            configuration(variant: variant))
        let name = variant == .event ? "VEVENT" : "VTODO"
        let item = try #require(before.nodes(named: name).first)
        let moved = try #require(after.nodes(named: name).first)
        let link = "note62://open?vault=0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d&note=plan-1"
        #expect(item.value("URL") == link)
        #expect(moved.value("URL") == link)
        #expect(unescape(item.value("DESCRIPTION") ?? "") == "Sport/Kolo.md\n" + link)
    }
}

/// A task of a note without an ID is in the feed as usual, without a link: the path names no note (#1030).
@Test func aNoteWithoutAnIDGivesNoLink() throws {
    for variant in [ICalVariant.event, .todo] {
        let root = export(
            [task("- [ ] Zavolat @2026-12-12", id: "n1", path: "Sport/Kolo.md", noteID: nil)],
            configuration(variant: variant))
        let item = try #require(root.nodes(named: variant == .event ? "VEVENT" : "VTODO").first)
        #expect(item.value("UID") == "n1@note62d")
        #expect(item.value("SUMMARY") == "Zavolat")
        #expect(item.value("URL") == nil)
        #expect(unescape(item.value("DESCRIPTION") ?? "") == "Sport/Kolo.md")
    }
}

@Test func longLinkIsFoldedAndUnfoldsToTheSameUrl() throws {
    let noteID = String(repeating: "Příliš žluťoučký kůň ", count: 4) + "plán"
    let text = ICalExport.generate(
        [task("- [ ] Zavolat @2026-12-12", id: "n1", noteID: noteID)], configuration: configuration(),
        generatedAt: stampDate)
    // At least one folded physical line of the URL property, none over 75 octets.
    let physical = text.components(separatedBy: "\r\n")
    let start = try #require(physical.firstIndex { $0.hasPrefix("URL:") })
    #expect(physical[start + 1].hasPrefix(" "))
    #expect(physical.allSatisfy { $0.utf8.count <= 75 })
    let root = try #require(parseICal(text))
    let url = try #require(root.nodes(named: "VEVENT").first?.value("URL"))
    #expect(url.hasPrefix("note62://open?vault=0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d&note=P%C5%99%C3%ADli%C5%A1"))
    #expect(url.hasSuffix("pl%C3%A1n"))
    #expect(url.unicodeScalars.allSatisfy { $0.isASCII })
}

@Test func specialCharactersInSummarySurviveParsing() throws {
    let root = export(
        [task("- [ ] Koupit mléko, chleba; a \\ zpětné lomítko @2026-12-12 #a", id: "n1")], configuration())
    let event = try #require(root.nodes(named: "VEVENT").first)
    #expect(unescape(event.value("SUMMARY") ?? "") == "Koupit mléko, chleba; a \\ zpětné lomítko")
}

// MARK: Time zone

@Test func utcFeedHasNoTimeZoneComponent() throws {
    let root = export(
        [task("- [ ] A @2026-12-11 09:30", id: "n1")], configuration(timeZone: TimeZone(identifier: "UTC")!))
    #expect(root.nodes(named: "VTIMEZONE").isEmpty)
    let event = try #require(root.nodes(named: "VEVENT").first)
    #expect(event.value("DTSTART") == "20261211T093000Z")
    #expect(event.property("DTSTART")?.parameters.isEmpty == true)
}

@Test func timeZoneComponentHasPragueTransitionsOf2026() throws {
    let root = export(
        [task("- [ ] Jaro @2026-03-29 02:30", id: "n1"), task("- [ ] Podzim @2026-10-25 02:30", id: "n2")],
        configuration())
    let zone = try #require(root.nodes(named: "VTIMEZONE").first)
    #expect(zone.value("TZID") == "Europe/Prague")
    #expect(root.children.first?.name == "VTIMEZONE")

    struct Onset: Equatable {
        var kind: String
        var start: String
        var from: String
        var to: String
    }
    let onsets = zone.children.map {
        Onset(
            kind: $0.name, start: $0.value("DTSTART") ?? "", from: $0.value("TZOFFSETFROM") ?? "",
            to: $0.value("TZOFFSETTO") ?? "")
    }
    #expect(
        onsets == [
            Onset(kind: "STANDARD", start: "20250101T000000", from: "+0100", to: "+0100"),
            Onset(kind: "DAYLIGHT", start: "20250330T020000", from: "+0100", to: "+0200"),
            Onset(kind: "STANDARD", start: "20251026T030000", from: "+0200", to: "+0100"),
            Onset(kind: "DAYLIGHT", start: "20260329T020000", from: "+0100", to: "+0200"),
            Onset(kind: "STANDARD", start: "20261025T030000", from: "+0200", to: "+0100"),
        ])
    #expect(zone.children.allSatisfy { $0.value("TZNAME") == nil })
}

@Test func timeZoneRangeFollowsTaskYears() throws {
    let root = export(
        [task("- [ ] A @2026-06-01 10:00", id: "n1"), task("- [ ] B @2028-06-01 10:00", id: "n2")], configuration())
    let zone = try #require(root.nodes(named: "VTIMEZONE").first)
    // initial observance + 2 transitions for each of 2025, 2026, 2027 and 2028
    #expect(zone.children.count == 1 + 4 * 2)
    #expect(zone.children.last?.value("DTSTART") == "20281029T030000")
}

@Test func zoneWithoutDaylightSavingHasOneObservance() throws {
    let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
    let root = export([task("- [ ] A @2026-06-01 10:00", id: "n1")], configuration(timeZone: tokyo))
    let zone = try #require(root.nodes(named: "VTIMEZONE").first)
    #expect(zone.children.count == 1)
    #expect(zone.children[0].value("TZOFFSETTO") == "+0900")
}

@Test func timesAroundDaylightSavingChangeKeepWallClock() throws {
    let tasks = [
        task("- [ ] Před @2026-03-29 01:50", id: "a"), task("- [ ] Mezera @2026-03-29 02:30", id: "b"),
        task("- [ ] Po @2026-03-29 03:10", id: "c"), task("- [ ] Dvakrát @2026-10-25 02:30", id: "d"),
    ]
    let root = export(tasks, configuration())
    let events = root.nodes(named: "VEVENT")
    #expect(
        events.compactMap { $0.value("DTSTART") } == [
            "20260329T015000", "20260329T023000", "20260329T031000", "20261025T023000",
        ])
    // The length is elapsed time, so no end is computed in wall clock time across the change.
    #expect(events.allSatisfy { $0.value("DTEND") == nil && $0.value("DURATION") == "PT15M" })
}

// MARK: Selection

@Test func recurringTaskIsWrittenOnceWithoutRRule() {
    let open = task("- [ ] Promazat řetěz @2026-12-20 every week", id: "new")
    let done = task("- [x] Promazat řetěz @2026-12-13 every week done:2026-12-13", id: "old")
    let text = ICalExport.generate([open, done], configuration: configuration(), generatedAt: stampDate)
    #expect(!text.contains("RRULE"))
    #expect(uids(export([open, done], configuration())) == ["new@note62d"])
    #expect(uids(export([open, done], configuration(completedDays: 7))) == ["old@note62d", "new@note62d"])
}

@Test func tasksWithoutDueAndCancelledAreLeftOut() {
    let tasks = [
        task("- [ ] Bez termínu", id: "a"), task("- [-] Zrušený @2026-12-12", id: "b"),
        task("- [@] Rozpracovaný @2026-12-12", id: "c"),
    ]
    #expect(uids(export(tasks, configuration(completedDays: 30))) == ["c@note62d"])
}

@Test func doneTasksAreKeptOnlyInTheWindowAndMarked() throws {
    let tasks = [
        task("- [x] Dnes @2026-12-11 done:2026-12-11", id: "today"),
        task("- [x] Před týdnem @2026-12-05 done:2026-12-05", id: "edge"),
        task("- [x] Před osmi dny @2026-12-03 done:2026-12-03", id: "old"),
        task("- [x] Bez data @2026-12-10", id: "undated"),
    ]
    #expect(uids(export(tasks, configuration())).isEmpty)
    // 7 days with today included: 2026-12-05 ... 2026-12-11.
    let root = export(tasks, configuration(completedDays: 7))
    #expect(uids(root) == ["edge@note62d", "today@note62d"])
    #expect(root.nodes(named: "VEVENT").first?.value("SUMMARY") == "\u{2713} Před týdnem")
}

@Test func filtersByFolderAndTag() {
    let tasks = [
        task("- [ ] A @2026-12-12 #kolo", id: "a", path: "Work/Plan.md"),
        task("- [ ] B @2026-12-12 #kolo", id: "b", path: "Workshop/Plan.md"),
        task("- [ ] C @2026-12-12 #prace", id: "c", path: "Work/Sub/Plan.md"),
        task("- [ ] D @2026-12-12", id: "d", path: "Inbox.md"),
    ]
    #expect(uids(export(tasks, configuration(folder: "Work"))) == ["a@note62d", "c@note62d"])
    #expect(uids(export(tasks, configuration(folder: "/Work/"))) == ["a@note62d", "c@note62d"])
    #expect(uids(export(tasks, configuration(tag: "kolo"))) == ["a@note62d", "b@note62d"])
    #expect(uids(export(tasks, configuration(tag: "#kolo"))) == ["a@note62d", "b@note62d"])
    #expect(uids(export(tasks, configuration(folder: "Work", tag: "kolo"))) == ["a@note62d"])
    #expect(uids(export(tasks, configuration(folder: "Neexistuje"))).isEmpty)
}

@Test func orderDoesNotDependOnInputAndDuplicateIdentitiesAreWrittenOnce() {
    let a = task("- [ ] A @2026-12-14 08:00", id: "a")
    let b = task("- [ ] B @2026-12-12", id: "b")
    let third = task("- [ ] C @2026-12-12 07:00", id: "c")
    let duplicate = task("- [ ] B znovu @2026-12-12", id: "b", path: "Other.md")
    let forward = ICalExport.generate([a, b, third, duplicate], configuration: configuration(), generatedAt: stampDate)
    let backward = ICalExport.generate(
        [duplicate, third, b, a], configuration: configuration(), generatedAt: stampDate)
    #expect(forward == backward)
    // Without a time before with a time on the same day.
    #expect(uids(export([a, b, third, duplicate], configuration())) == ["b@note62d", "c@note62d", "a@note62d"])
}

@Test func sameInputGivesSameBytes() {
    let tasks = [task("- [ ] A @2026-12-12 10:00 #x", id: "a"), task("- [ ] B @2026-12-12", id: "b")]
    let first = ICalExport.data(tasks, configuration: configuration(alarm: 5), generatedAt: stampDate)
    let second = ICalExport.data(tasks, configuration: configuration(alarm: 5), generatedAt: stampDate)
    #expect(first == second)
    let later = ICalExport.data(
        tasks, configuration: configuration(alarm: 5), generatedAt: stampDate.addingTimeInterval(60))
    #expect(first != later)
}

// MARK: Alarm and VTODO

@Test func alarmForTimedTask() throws {
    let root = export([task("- [ ] A @2026-12-12 10:00", id: "a")], configuration(alarm: 10))
    let event = try #require(root.nodes(named: "VEVENT").first)
    let alarm = try #require(event.nodes(named: "VALARM").first)
    #expect(alarm.value("ACTION") == "DISPLAY")
    #expect(alarm.value("TRIGGER") == "-PT10M")
    #expect(alarm.value("DESCRIPTION") == "A")
}

@Test func todoVariant() throws {
    let tasks = [
        task("- [ ] Otevřený @2026-12-12 10:00 !", id: "open"), task("- [@] Rozpracovaný @2026-12-13", id: "wip"),
        task("- [x] Hotový @2026-12-10 done:2026-12-10", id: "done"),
    ]
    let root = export(tasks, configuration(variant: .todo, alarm: 5, completedDays: 7))
    #expect(root.nodes(named: "VEVENT").isEmpty)
    let todos = root.nodes(named: "VTODO")
    #expect(todos.compactMap { $0.value("UID") } == ["done@note62d", "open@note62d", "wip@note62d"])
    #expect(todos[0].value("STATUS") == "COMPLETED")
    #expect(todos[0].value("COMPLETED") == "20261209T230000Z")
    #expect(todos[0].value("DUE") == "20261210")
    #expect(todos[0].value("SUMMARY") == "Hotový")
    #expect(todos[1].value("STATUS") == "NEEDS-ACTION")
    #expect(todos[1].property("DUE")?.parameters["TZID"] == "Europe/Prague")
    #expect(todos[1].value("DUE") == "20261212T100000")
    #expect(todos[1].value("PRIORITY") == "9")
    #expect(todos[1].nodes(named: "VALARM").first?.property("TRIGGER")?.parameters["RELATED"] == "END")
    #expect(todos[2].value("STATUS") == "IN-PROCESS")
    #expect(todos.allSatisfy { $0.value("DTSTART") == nil && $0.value("DTEND") == nil })
}

@Test func outputUsesCRLFAndEndsWithIt() {
    let text = ICalExport.generate(
        [task("- [ ] A @2026-12-12", id: "a")], configuration: configuration(), generatedAt: stampDate)
    #expect(text.hasPrefix("BEGIN:VCALENDAR\r\n"))
    #expect(text.hasSuffix("END:VCALENDAR\r\n"))
    #expect(!text.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
}

@Test func durationFormat() throws {
    let long = export([task("- [ ] A @2026-12-12 10:00", id: "a")], configuration(minutes: 90))
    #expect(long.nodes(named: "VEVENT").first?.value("DURATION") == "PT1H30M")
    let hour = export([task("- [ ] A @2026-12-12 10:00", id: "a")], configuration(minutes: 60))
    #expect(hour.nodes(named: "VEVENT").first?.value("DURATION") == "PT1H")
    let clamped = export([task("- [ ] A @2026-12-12 10:00", id: "a")], configuration(minutes: 0))
    #expect(clamped.nodes(named: "VEVENT").first?.value("DURATION") == "PT1M")
}

/// The start of an event on the change day is written as the wall clock time the user typed; the offsets around
/// it come from the VTIMEZONE, so a client resolves 02:50 (spring, does not exist) and 02:30 (autumn, twice)
/// with the offset before the change.
@Test func changeDayStartsAreKeptAsWrittenWithTheOffsetsAroundThem() throws {
    let root = export(
        [task("- [ ] Jaro @2026-03-29 02:50", id: "a"), task("- [ ] Podzim @2026-10-25 02:30", id: "b")],
        configuration())
    let events = root.nodes(named: "VEVENT")
    #expect(events[0].value("DTSTART") == "20260329T025000")
    #expect(events[0].value("DURATION") == "PT15M")
    #expect(events[1].value("DTSTART") == "20261025T023000")
    let zone = try #require(root.nodes(named: "VTIMEZONE").first)
    let spring = try #require(zone.children.first { $0.value("DTSTART") == "20260329T020000" })
    #expect(spring.value("TZOFFSETFROM") == "+0100" && spring.value("TZOFFSETTO") == "+0200")
    let autumn = try #require(zone.children.first { $0.value("DTSTART") == "20261025T030000" })
    #expect(autumn.value("TZOFFSETFROM") == "+0200" && autumn.value("TZOFFSETTO") == "+0100")
}

@Test func postponedTaskIsExportedAsNotActiveAndWithoutAlarm() {
    let postponed = task("- [~] Odložený @2026-12-20 09:00 #kolo", id: "p1")
    let events = export([postponed], configuration(alarm: 10))
    let event = events.nodes(named: "VEVENT").first
    #expect(event?.value("STATUS") == "TENTATIVE")
    #expect(event?.nodes(named: "VALARM").isEmpty == true)
    let todos = export([postponed], configuration(variant: .todo, alarm: 10))
    let todo = todos.nodes(named: "VTODO").first
    #expect(todo?.value("STATUS") == "NEEDS-ACTION")
    #expect(todo?.value("DUE") != nil)
    #expect(todo?.nodes(named: "VALARM").isEmpty == true)
    // the open task of the same time keeps its alarm
    let open = export([task("- [ ] Otevřený @2026-12-20 09:00", id: "o1")], configuration(alarm: 10))
    #expect(open.nodes(named: "VEVENT").first?.nodes(named: "VALARM").count == 1)
}

@Test func allDayWritesATimedTaskAsADateWithTheSameUID() {
    let timed = task("- [ ] Schůzka @2026-12-20 09:00", id: "t1")
    var all = configuration(alarm: 10)
    all.allDay = true
    let plain = export([timed], configuration(alarm: 10))
    let wide = export([timed], all)
    #expect(uids(plain) == uids(wide))
    let event = wide.nodes(named: "VEVENT").first
    #expect(event?.property("DTSTART")?.parameters["VALUE"] == "DATE")
    #expect(event?.value("DTSTART") == "20261220")
    #expect(event?.value("DTEND") == "20261221")
    #expect(event?.nodes(named: "VALARM").isEmpty == true)
    #expect(wide.nodes(named: "VTIMEZONE").isEmpty)
    #expect(plain.nodes(named: "VTIMEZONE").count == 1)
}

@Test func severalIncludeTagsAreOrAndExcludeTagsWin() {
    let tasks = [
        task("- [ ] A @2026-12-12 #kolo", id: "a", path: "Work/Plan.md"),
        task("- [ ] B @2026-12-12 #narozeniny", id: "b", path: "Work/Plan.md"),
        task("- [ ] C @2026-12-12 #kolo #narozeniny", id: "c", path: "Other/Plan.md"),
        task("- [ ] D @2026-12-12 #Příliš", id: "d", path: "Other/Plan.md"),
        task("- [ ] E @2026-12-12", id: "e", path: "Other/Plan.md"),
    ]
    func ids(_ configuration: ICalConfiguration) -> [String] { uids(export(tasks, configuration)) }
    #expect(ids(configuration(tags: ["kolo", "#NARozeniny"])) == ["a@note62d", "b@note62d", "c@note62d"])
    #expect(ids(configuration(tag: "kolo", tags: ["narozeniny"])) == ["a@note62d", "b@note62d", "c@note62d"])
    #expect(ids(configuration(tags: ["narozeniny", "narozeniny"])) == ["b@note62d", "c@note62d"])
    #expect(ids(configuration(excludeTags: ["narozeniny"])) == ["a@note62d", "d@note62d", "e@note62d"])
    #expect(ids(configuration(excludeTags: ["kolo", "#narozeniny"])) == ["d@note62d", "e@note62d"])
    #expect(ids(configuration(tags: ["kolo"], excludeTags: ["narozeniny"])) == ["a@note62d"])
    #expect(ids(configuration(folder: "Other", excludeTags: ["narozeniny"])) == ["d@note62d", "e@note62d"])
    // The composed and the decomposed spelling, and the case, are one tag.
    #expect(
        ids(configuration(tags: ["p\u{0159}\u{00ED}li\u{0161}".decomposedStringWithCanonicalMapping])) == ["d@note62d"])
    #expect(
        ids(configuration(excludeTags: ["PŘÍLIŠ".decomposedStringWithCanonicalMapping])).contains("d@note62d") == false)
}

@Test func nestedTagsMatchOnlyTheWholeTagLikeTheTagFilter() {
    let tasks = [task("- [ ] F @2026-12-12 #projekt/a", id: "f")]
    #expect(uids(export(tasks, configuration(tag: "projekt"))).isEmpty)
    #expect(uids(export(tasks, configuration(tags: ["projekt"]))).isEmpty)
    #expect(uids(export(tasks, configuration(tags: ["projekt/a"]))) == ["f@note62d"])
    #expect(uids(export(tasks, configuration(excludeTags: ["projekt"]))) == ["f@note62d"])
    #expect(uids(export(tasks, configuration(excludeTags: ["projekt/a"]))).isEmpty)
}
