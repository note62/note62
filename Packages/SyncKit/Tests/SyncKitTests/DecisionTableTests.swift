import Foundation
import Testing

@testable import SyncKit

@Suite struct DecisionTableTests {
    private static let base = SyncBaseEntry(hash: "B", size: 1, modified: 1, remoteVersion: "v1", recordedAt: 10)

    private struct Row: CustomTestStringConvertible, Sendable {
        var name: String
        var base: SyncBaseEntry?
        var local: LocalState
        var remote: RemoteState
        var expected: SyncDecision
        var testDescription: String { name }
    }

    private static let rows: [Row] = [
        // The nine rows of docs/06-sync.md (L vs B, R vs B).
        Row(
            name: "unchanged both", base: base, local: .present(hash: "B"), remote: .present(version: "v1", hash: nil),
            expected: .nothing),
        Row(
            name: "local changed", base: base, local: .present(hash: "L"), remote: .present(version: "v1", hash: nil),
            expected: .upload),
        Row(
            name: "remote changed", base: base, local: .present(hash: "B"),
            remote: .present(version: "v2", hash: nil), expected: .download),
        Row(
            name: "both changed, same hash", base: base, local: .present(hash: "L"),
            remote: .present(version: "v2", hash: "L"), expected: .adoptBase),
        Row(
            name: "both changed, different hash", base: base, local: .present(hash: "L"),
            remote: .present(version: "v2", hash: "R"), expected: .conflict),
        Row(
            name: "both changed, remote hash unknown", base: base, local: .present(hash: "L"),
            remote: .present(version: "v2", hash: nil), expected: .compareContent),
        Row(
            name: "local deleted, remote unchanged", base: base, local: .absent,
            remote: .present(version: "v1", hash: nil), expected: .deleteRemote),
        Row(
            name: "local unchanged, remote deleted", base: base, local: .present(hash: "B"), remote: .absent,
            expected: .deleteLocal),
        Row(
            name: "local deleted, remote changed", base: base, local: .absent,
            remote: .present(version: "v2", hash: nil), expected: .download),
        Row(
            name: "local changed, remote deleted", base: base, local: .present(hash: "L"), remote: .absent,
            expected: .upload),
        // Beyond the table.
        Row(name: "both deleted", base: base, local: .absent, remote: .absent, expected: .forget),
        Row(
            name: "weak ETag is the same version", base: base, local: .present(hash: "B"),
            remote: .present(version: "W/v1", hash: nil), expected: .nothing),
        Row(
            name: "remote version changed, content equal", base: base, local: .present(hash: "B"),
            remote: .present(version: "v2", hash: "B"), expected: .adoptBase),
        Row(
            name: "local changed, remote version moved but the known hash is the recorded one", base: base,
            local: .present(hash: "L"), remote: .present(version: "v2", hash: "B"), expected: .upload),
        Row(
            name: "local deleted, remote version moved but the known hash is the recorded one", base: base,
            local: .absent, remote: .present(version: "v2", hash: "B"), expected: .deleteRemote),
        Row(
            name: "same version but a different known remote hash is a remote change", base: base,
            local: .present(hash: "B"), remote: .present(version: "v1", hash: "R"), expected: .download),
        Row(
            name: "same version, different hash, local changed too", base: base, local: .present(hash: "L"),
            remote: .present(version: "v1", hash: "R"), expected: .conflict),
        Row(
            name: "same version, equal known hash is no change", base: base, local: .present(hash: "L"),
            remote: .present(version: "v1", hash: "B"), expected: .upload),
        Row(
            name: "local deletion against a remote file that has other content under the same version", base: base,
            local: .absent, remote: .present(version: "v1", hash: "R"), expected: .download),
        Row(name: "no base: nothing anywhere", base: nil, local: .absent, remote: .absent, expected: .nothing),
        Row(name: "no base: new local", base: nil, local: .present(hash: "L"), remote: .absent, expected: .upload),
        Row(
            name: "no base: new remote", base: nil, local: .absent, remote: .present(version: "v1", hash: nil),
            expected: .download),
        Row(
            name: "no base: created on both, equal", base: nil, local: .present(hash: "X"),
            remote: .present(version: "v1", hash: "X"), expected: .adoptBase),
        Row(
            name: "no base: created on both, different", base: nil, local: .present(hash: "X"),
            remote: .present(version: "v1", hash: "Y"), expected: .conflict),
        Row(
            name: "no base: created on both, unknown", base: nil, local: .present(hash: "X"),
            remote: .present(version: "v1", hash: nil), expected: .compareContent),
    ]

    @Test(arguments: rows)
    private func decision(_ row: Row) {
        #expect(decideSync(base: row.base, local: row.local, remote: row.remote) == row.expected)
    }
}
