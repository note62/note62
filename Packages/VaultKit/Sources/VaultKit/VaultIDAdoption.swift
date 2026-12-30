import Foundation

/// A vault takes another ID (#1008, `docs/01-architektura.md`, "Sdílené ID vaultu"): the shared ID of the vault
/// that the synchronization found on the server. Everything kept under the old ID moves to the new one in one step
/// that a crash cannot break: nothing is copied, nothing is synchronized again, no history is lost.
///
/// The step is a journal (`Application Support/Note62/vault-id-adoption/<old ID>.json`) written first and removed
/// last; every part after it can run again:
/// 1. `vault.json` gets the new ID (keeping every other key). A vault that has neither ID any more (another folder
///    took its place) ends the adoption: nothing else moves.
/// 2. The support folder (``VaultSupportFolder``) is renamed, or merged into the folder of the new ID when that is
///    there already (never overwriting, as the earlier rename to lowercase). Only the sync state is not joined: it
///    describes the files of one folder, so the vault keeps its own and the one found there is dropped.
/// 3. The steps of the app (window state, remembered vaults, Keychain items, the sync account lives in the
///    support folder and moves with it).
///
/// After a crash ``finishPending(applicationSupport:steps:)`` (at the start, before a vault is opened) runs the
/// journal again. Whoever asks for the support folder of the new ID gets the folder moved first (see
/// ``VaultSupportFolder/root(applicationSupport:vaultID:)``), so a vault already rewritten never starts empty.
public enum VaultIDAdoption {
    /// One adoption that has started and has not finished.
    public struct Record: Codable, Sendable, Equatable {
        public var from: UUID
        public var to: UUID
        /// The root of the vault (its `vault.json` is rewritten).
        public var vaultPath: String

        public init(from: UUID, to: UUID, vaultPath: String) {
            self.from = from
            self.to = to
            self.vaultPath = vaultPath
        }
    }

    /// A part of the adoption that the app adds (UserDefaults keys, Keychain items). It must be idempotent: after a
    /// crash it runs again, possibly after it did its work.
    public typealias Step = @Sendable (_ from: UUID, _ to: UUID) throws -> Void

    static let journalFolderName = "vault-id-adoption"

    static func journalFolder(applicationSupport: URL) -> URL {
        applicationSupport.appendingPathComponent("Note62", isDirectory: true)
            .appendingPathComponent(journalFolderName, isDirectory: true)
    }

    static func journalURL(applicationSupport: URL, from: UUID) -> URL {
        journalFolder(applicationSupport: applicationSupport)
            .appendingPathComponent(VaultSupportFolder.name(for: from) + ".json")
    }

    /// Gives the vault at `root`, whose ID is `from`, the ID `to`. The vault must not be open in this process (its
    /// index and history live in the folder that moves).
    ///
    /// - Throws: when the journal cannot be written (nothing changed) or a later part fails (the journal stays and
    ///   ``finishPending(applicationSupport:steps:)`` completes it).
    public static func adopt(
        vaultAt root: URL, from: UUID, to: UUID, applicationSupport: URL, steps: [Step] = []
    ) throws {
        guard from != to else { return }
        let record = Record(from: from, to: to, vaultPath: root.standardizedFileURL.path)
        let journal = journalURL(applicationSupport: applicationSupport, from: from)
        try FileManager.default.createDirectory(
            at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: journal, options: .atomic)
        try finish(record, journal: journal, applicationSupport: applicationSupport, steps: steps)
    }

    /// The adoptions a crash or an unreachable vault left unfinished.
    public static func pending(applicationSupport: URL) -> [Record] {
        let folder = journalFolder(applicationSupport: applicationSupport)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().compactMap { name in
            guard name.hasSuffix(".json"),
                let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path)
            else { return nil }
            return try? JSONDecoder().decode(Record.self, from: data)
        }
    }

    /// Completes every pending adoption. Returns the ones that still could not finish (a vault on a disk that is
    /// not mounted); they are tried again at the next call.
    @discardableResult
    public static func finishPending(applicationSupport: URL, steps: [Step] = []) -> [Record] {
        pending(applicationSupport: applicationSupport).filter { record in
            let journal = journalURL(applicationSupport: applicationSupport, from: record.from)
            return (try? finish(record, journal: journal, applicationSupport: applicationSupport, steps: steps)) == nil
        }
    }

    private static func finish(_ record: Record, journal: URL, applicationSupport: URL, steps: [Step]) throws {
        let root = URL(fileURLWithPath: record.vaultPath, isDirectory: true)
        switch try Vault.replaceVaultID(at: root, from: record.from, to: record.to) {
        case .otherVault:
            // The folder holds another vault now: its data are not this vault's to move.
            try? FileManager.default.removeItem(at: journal)
            return
        case .replaced, .alreadyReplaced:
            break
        }
        try moveSupportFolder(of: record, applicationSupport: applicationSupport)
        for step in steps { try step(record.from, record.to) }
        try FileManager.default.removeItem(at: journal)
    }

    /// Moves the support folder of `record.from` to `record.to`, or merges it into it (what is there already
    /// stays). Throws when anything could not move, so the journal stays and a later run tries again.
    /// `move` renames one item; a test stops the work with it at any point.
    static func moveSupportFolder(
        of record: Record, applicationSupport: URL,
        move: (URL, URL) throws -> Void = { try FileManager.default.moveItem(at: $0, to: $1) }
    ) throws {
        let parent = applicationSupport.appendingPathComponent("Note62", isDirectory: true)
        VaultSupportFolder.adoptLegacyFolder(in: parent, vaultID: record.from)
        let source = parent.appendingPathComponent(VaultSupportFolder.name(for: record.from), isDirectory: true)
        let destination = parent.appendingPathComponent(VaultSupportFolder.name(for: record.to), isDirectory: true)
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        if FileManager.default.fileExists(atPath: destination.path) {
            try replaceSyncFolder(in: destination, withStatesOf: source, move: move)
            try merge(source, into: destination, move: move)
        } else {
            try move(source, destination)
        }
    }

    /// Puts the `sync` folder of `source` in the place of the one in `destination` when it holds sync states. Those of
    /// `destination` were recorded for another folder: read as the state of this one, a file that never was here would
    /// look deleted. The other files of `destination` (the account) win as in the merge.
    ///
    /// The states move in one rename at the end, so a crash at any point leaves them all in `source` (this runs again)
    /// or all in `destination` (nothing is left to do).
    private static func replaceSyncFolder(
        in destination: URL, withStatesOf source: URL, move: (URL, URL) throws -> Void
    ) throws {
        let fileManager = FileManager.default
        func isState(_ name: String) -> Bool { name.hasPrefix(VaultSupportFolder.syncStatePrefix) }
        let own = source.appendingPathComponent("sync", isDirectory: true)
        let other = destination.appendingPathComponent("sync", isDirectory: true)
        guard fileManager.fileExists(atPath: own.path), fileManager.fileExists(atPath: other.path),
            try fileManager.contentsOfDirectory(atPath: own.path).contains(where: isState)
        else { return }
        for name in try fileManager.contentsOfDirectory(atPath: other.path) where !isState(name) {
            let target = own.appendingPathComponent(name)
            if fileManager.fileExists(atPath: target.path) { try fileManager.removeItem(at: target) }
            try move(other.appendingPathComponent(name), target)
        }
        try fileManager.removeItem(at: other)
        try move(own, other)
    }

    /// Moves what `destination` lacks from `source` into it, folder by folder. Something in the way (a file where
    /// a folder is to go) or a failed move throws; the files both sides have stay as they are in `destination`.
    private static func merge(_ source: URL, into destination: URL, move: (URL, URL) throws -> Void) throws {
        let fileManager = FileManager.default
        guard isDirectory(destination) else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: destination])
        }
        for name in try fileManager.contentsOfDirectory(atPath: source.path) {
            let from = source.appendingPathComponent(name)
            let to = destination.appendingPathComponent(name)
            if !fileManager.fileExists(atPath: to.path) {
                try move(from, to)
            } else if isDirectory(from) {
                try merge(from, into: to, move: move)
            }
        }
        if try fileManager.contentsOfDirectory(atPath: source.path).isEmpty { try fileManager.removeItem(at: source) }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    /// The support folder of `vaultID` is asked for: an adoption to `vaultID` whose journal is still there moves
    /// the old folder first, once the `vault.json` of that vault carries the new ID. Before that the old folder is
    /// still the vault's own (another copy of the vault may be asking), and `finishPending` moves it in order.
    static func moveFolders(adoptedAs vaultID: UUID, in parent: URL) {
        let folder = parent.appendingPathComponent(journalFolderName, isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.hasSuffix(".json") {
            guard let data = FileManager.default.contents(atPath: folder.appendingPathComponent(name).path),
                let record = try? JSONDecoder().decode(Record.self, from: data), record.to == vaultID,
                record.hasNewIDInVault
            else { continue }
            // A failure leaves the journal, whose recovery tries again and reports it.
            try? moveSupportFolder(of: record, applicationSupport: parent.deletingLastPathComponent())
        }
    }
}

extension VaultIDAdoption.Record {
    /// Whether the `vault.json` of the vault already has `to`.
    public var hasNewIDInVault: Bool {
        let manifest = URL(fileURLWithPath: vaultPath, isDirectory: true)
            .appendingPathComponent(Vault.metadataFolderName).appendingPathComponent("vault.json")
        return (try? Vault.readManifestAndBytes(at: manifest))?.manifest.vaultID == to
    }
}

extension Vault {
    /// What ``replaceVaultID(at:from:to:)`` found.
    enum VaultIDReplacement: Equatable {
        case replaced
        /// `vault.json` already has the new ID.
        case alreadyReplaced
        /// `vault.json` has neither ID: another vault is there now.
        case otherVault
    }

    /// Writes `to` as the ID of the vault at `root` when its `vault.json` has `from`, under the lock of
    /// `vault.json` and keeping every other key as written.
    ///
    /// - Throws: when `vault.json` cannot be read or written (a disk that is not mounted, no access).
    static func replaceVaultID(at root: URL, from: UUID, to: UUID) throws -> VaultIDReplacement {
        let manifestURL = root.appendingPathComponent(metadataFolderName).appendingPathComponent("vault.json")
        // `Vault.open` would make a new `vault.json` with a new ID where there is none.
        guard FileKind.of(path: manifestURL.path) == .file else { throw VaultError.invalidManifest(manifestURL.path) }
        // Only `vault.json` is written: settings that cannot be read do not stand in the way.
        let vault = try Vault.open(at: root, ignore: IgnoreRules(patterns: []))
        return try vault.serializingFolderRoles(requireLock: true) { _ in
            var (current, existing) = try readManifestAndBytes(at: manifestURL)
            if current.vaultID == to { return .alreadyReplaced }
            guard current.vaultID == from else { return .otherVault }
            current.vaultID = to
            let data = try encodeManifest(current, keepingUnknownKeysOf: existing)
            let directory = try vault.openDirectory([metadataFolderName], create: false, path: manifestURL.path)
            defer { close(directory) }
            try AtomicFile.write(data, inDirectory: directory, name: "vault.json", path: manifestURL.path)
            return .replaced
        }
    }
}
