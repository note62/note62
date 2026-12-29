import Foundation
import Testing

@testable import VaultKit

@Suite struct ShareClipCardTests {
    private let address = URL(string: "https://example.com/place?a=1,2")!

    private func holdsOnly(_ lines: String..., names: [String] = ["Jan Sample"]) -> Bool {
        let card = (["BEGIN:VCARD", "VERSION:3.0"] + lines + ["END:VCARD"]).joined(separator: "\r\n")
        return ShareClipCard.holdsOnly(address: address, names: names, card: Data(card.utf8))
    }

    @Test func aCardWithTheAddressAndTheTitleSaysNothingMore() {
        #expect(holdsOnly())
        #expect(holdsOnly("N:Sample;Jan;;;", "FN:Jan Sample", "ORG:", "TEL:", "ADR:;;;;;;", "PRODID:x", "UID:1"))
        #expect(holdsOnly("item1.URL;type=pref:https://example.com/place?a=1\\,2", "item1.X-ABLabel:map"))
        #expect(holdsOnly("URL:https://example.com/pl", " ace?a=1,2", "FN:example.com", names: []))
    }

    @Test func anythingElseCountsAsMore() {
        #expect(!holdsOnly("FN:Another Name"))
        #expect(!holdsOnly("FN:Jan Sample", names: []))
        #expect(!holdsOnly("URL:https://example.com/other"))
        #expect(!holdsOnly("TEL;TYPE=CELL:+000 000 000"))
        #expect(!holdsOnly("ADR:;;Sample Street 1;;;;"))
        #expect(!holdsOnly("NOTE:synthetic"))
        #expect(!holdsOnly("X-UNKNOWN:1"))
        #expect(!holdsOnly("a line without a property"))
    }

    @Test func aSlashAtTheEndMattersExceptAfterTheHost() {
        func same(_ address: String, _ card: String) -> Bool {
            ShareClipCard.holdsOnly(
                address: URL(string: address)!, names: [], card: Data("BEGIN:VCARD\nURL:\(card)\nEND:VCARD".utf8))
        }
        #expect(same("https://example.com", "https://example.com/"))
        #expect(same("https://example.com/?a=1", "https://example.com?a=1"))
        #expect(!same("https://example.com/place", "https://example.com/place/"))
        #expect(!same("https://example.com/?a=1", "https://example.com/?a=1/"))
    }

    /// A record of an older build has the text that came with an address and a card in `text`.
    @Test func theTextOfAnOlderRecordStaysInTheWebClip() {
        func note(selection: String?, text: String?) -> String {
            let clip = ShareClip(url: address.absoluteString, selection: selection, text: text, captured: .now)
            return WebClipNote.text(for: clip, url: address)
        }
        #expect(note(selection: nil, text: "Open today").contains("\n\n> Open today\n"))
        #expect(note(selection: "One", text: "Two").contains("\n\n> One\n\n> Two\n"))
        #expect(note(selection: "One", text: "One").components(separatedBy: "> One").count == 2)
    }

    @Test func aCardThatCannotBeReadCountsAsMore() {
        func check(_ data: Data) -> Bool { ShareClipCard.holdsOnly(address: address, names: [], card: data) }
        #expect(!check(Data()))
        #expect(!check(Data([0xFF, 0xFE, 0x42])))
        #expect(!check(Data("BEGIN:VCALENDAR\r\nEND:VCALENDAR".utf8)))
        let spaces = String(repeating: "\r\n", count: ShareClipCard.readLimit)
        #expect(!check(Data(("BEGIN:VCARD" + spaces + "END:VCARD").utf8)))
    }

    @Test func onlyCardsBesideAnAddressMakeAWebClip() {
        let card = ShareClipFile(path: "0/Sample.VCF")
        let picture = ShareClipFile(path: "1/a.png", photo: true)
        func content(_ url: String, _ files: [ShareClipFile]) -> ShareClip.Content? {
            ShareClip(url: url, files: files, captured: .now).content
        }
        #expect(content(address.absoluteString, [card]) == .link(address))
        #expect(content(address.absoluteString, [card, picture]) == .files([card, picture]))
        #expect(content("", [card]) == .files([card]))
    }

    @Test func aDroppedCardLeavesTheOtherFilesAndTheirNumbers() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "n62-card-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func file(_ name: String, _ text: String) throws -> URL {
            let url = root.appending(path: name)
            try Data(text.utf8).write(to: url)
            return url
        }
        var staging = ShareClipMailbox(directory: root.appending(path: "ShareClips")).staging()
        try staging.add(try file("only.vcf", "BEGIN:VCARD\nURL:\(address.absoluteString)\nEND:VCARD"))
        try staging.add(try file("more.vcf", "BEGIN:VCARD\nTEL:000\nEND:VCARD"))
        staging.dropCards(of: address, names: [])
        #expect(staging.files.map(\.path) == ["1/more.vcf"])
        try staging.add(try file("a.txt", "text"))
        #expect(staging.files.map(\.path) == ["1/more.vcf", "2/a.txt"])
        let folders = try FileManager.default.contentsOfDirectory(atPath: staging.directory.path).sorted()
        #expect(folders == ["1", "2"])
    }
}
