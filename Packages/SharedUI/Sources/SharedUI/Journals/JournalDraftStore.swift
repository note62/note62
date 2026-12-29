import Foundation
import LockKit
import VaultKit

/// The unfinished entries of New Entry on the device, for when the system ends the app (docs/09): one per journal, in
/// the storage of the app, never in the vault. They cannot be read while the device is locked and are left out of
/// backups. The entry of a protected journal is only ever written encrypted, with the public key of the notes (docs/16).
///
/// The folder of a journal holds `journal` (its path), `entry.json` and the pictures; an encrypted file has the suffix
/// of a locked one.
struct JournalDraftStore: Sendable {
    struct Entry: Codable, Equatable {
        struct Pick: Codable, Equatable {
            var id: UUID
            var text: String?
            /// The extension of the picture, whose file is named after the ID.
            var photo: String?
        }

        var date: String
        var text: String
        var place: String
        var placeSource: JournalEntryDraft.PlaceSource
        var picks: [Pick]
    }

    enum Kept {
        case nothing
        /// Encrypted, and the notes are locked.
        case locked
        /// It is there and the system does not give it out now (the device is locked).
        case unreadable
        case entry(Entry, photos: [UUID: JournalPhoto], isEncrypted: Bool)
    }

    /// The sheets that write the entries, by the folder: a second window neither reads nor replaces them.
    @MainActor private static var owners: [String: OpenEntryDraft] = [:]

    private static let entryName = "entry.json"
    private static let journalName = "journal"
    private let directory: URL

    init(applicationSupport: URL, vaultID: UUID) {
        directory = VaultSupportFolder.root(applicationSupport: applicationSupport, vaultID: vaultID)
            .appendingPathComponent("JournalDrafts", isDirectory: true)
    }

    private func folder(_ journal: String) -> URL {
        directory.appendingPathComponent(JournalStore.identifier(for: journal), isDirectory: true)
    }

    // MARK: - Whose it is

    /// Whether `draft` has the entry of `journal` from now on; `false` while another sheet has it.
    @MainActor func claim(_ journal: String, for draft: JournalEntryDraft) -> Bool {
        let key = folder(journal).path
        if let owner = Self.owners[key]?.draft, owner !== draft { return false }
        Self.owners[key] = OpenEntryDraft(draft: draft)
        return true
    }

    @MainActor func release(_ journal: String, by draft: JournalEntryDraft) {
        let key = folder(journal).path
        if Self.owners[key]?.draft === draft { Self.owners[key] = nil }
    }

    // MARK: - Files

    /// Keeps the entry, encrypted when there is a `key`. What was there before goes only when everything is written, so
    /// an encrypted entry leaves no readable file. `false` when it could not be written; the one before stays.
    func keep(_ entry: Entry, photos: [UUID: JournalPhoto], of journal: String, key: LockPublicKey?) -> Bool {
        let folder = folder(journal)
        var written: Set<String> = [Self.journalName]
        func write(_ name: String, _ data: Data, onlyNew: Bool = false) -> Bool {
            let stored = key == nil ? name : name + Vault.lockedSuffix
            written.insert(stored)
            let file = folder.appendingPathComponent(stored)
            if onlyNew, FileManager.default.fileExists(atPath: file.path) { return true }
            guard let key else { return Self.write(data, to: file) }
            guard let encrypted = try? LockedFile.encrypt(data, to: key) else { return false }
            return Self.write(encrypted, to: file)
        }
        guard makeFolder(folder), Self.write(Data(journal.utf8), to: folder.appendingPathComponent(Self.journalName))
        else { return false }
        for pick in entry.picks {
            guard let photo = photos[pick.id] else { continue }
            guard write(Self.name(of: pick.id, photo.fileExtension), photo.data, onlyNew: true) else { return false }
        }
        guard let json = try? JSONEncoder().encode(entry), write(Self.entryName, json) else { return false }
        for name in Self.names(in: folder) where !written.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        return true
    }

    /// What is kept of `journal`; `session` opens an encrypted entry.
    func kept(of journal: String, session: LockSession?) -> Kept {
        let folder = folder(journal)
        let names = Set(Self.names(in: folder))
        func read(_ name: String) -> Data? {
            let sealed = name + Vault.lockedSuffix
            // Both are there only when the app ended while the entry was being encrypted: the readable one is whole.
            if names.contains(name) { return try? Data(contentsOf: folder.appendingPathComponent(name)) }
            guard names.contains(sealed), let data = try? Data(contentsOf: folder.appendingPathComponent(sealed))
            else { return nil }
            return try? session?.decrypt(data)
        }
        if session == nil, !names.contains(Self.entryName), names.contains(Self.entryName + Vault.lockedSuffix) {
            return .locked
        }
        for name in [Self.entryName, Self.entryName + Vault.lockedSuffix] where names.contains(name) {
            let file = folder.appendingPathComponent(name)
            guard (try? Data(contentsOf: file)) != nil else { return .unreadable }
        }
        guard let json = read(Self.entryName), let entry = try? JSONDecoder().decode(Entry.self, from: json) else {
            return .nothing
        }
        var photos: [UUID: JournalPhoto] = [:]
        for pick in entry.picks {
            guard let fileExtension = pick.photo, let data = read(Self.name(of: pick.id, fileExtension)) else {
                continue
            }
            photos[pick.id] = JournalPhoto(data: data, fileExtension: fileExtension)
        }
        return .entry(entry, photos: photos, isEncrypted: !names.contains(Self.entryName))
    }

    func remove(_ journal: String) {
        try? FileManager.default.removeItem(at: folder(journal))
    }

    /// The vault is not remembered any more.
    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The entries follow their journals to the new names.
    func follow(_ map: (String) -> String) {
        for (folder, journal) in journals() {
            let new = map(journal)
            guard new != journal else { continue }
            let target = self.folder(new)
            if target != folder {
                // What waits there belongs to a journal that is gone.
                try? FileManager.default.removeItem(at: target)
                guard (try? FileManager.default.moveItem(at: folder, to: target)) != nil else { continue }
            }
            _ = Self.write(Data(new.utf8), to: target.appendingPathComponent(Self.journalName))
        }
    }

    /// Encrypts the readable entries of the journals that are protected now.
    func seal(where isProtected: (String) -> Bool, key: () -> LockPublicKey?) {
        for (folder, journal) in journals() where isProtected(journal) {
            let readable = Self.names(in: folder).filter {
                $0 != Self.journalName && !$0.hasSuffix(Vault.lockedSuffix)
            }
            // The entry last: until it is encrypted, the readable one counts.
            guard !readable.isEmpty, let key = key() else { continue }
            for name in readable.sorted(by: { $1 == Self.entryName && $0 != Self.entryName }) {
                let file = folder.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: file), let encrypted = try? LockedFile.encrypt(data, to: key),
                    Self.write(encrypted, to: folder.appendingPathComponent(name + Vault.lockedSuffix))
                else { break }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private func journals() -> [(folder: URL, journal: String)] {
        Self.names(in: directory).compactMap { name in
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            let path = try? String(contentsOf: folder.appendingPathComponent(Self.journalName), encoding: .utf8)
            return path.map { (folder, $0) }
        }
    }

    private static func name(of pick: UUID, _ fileExtension: String) -> String {
        pick.uuidString + "." + fileExtension
    }

    private static func names(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    private func makeFolder(_ folder: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var root = directory
            guard try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true else {
                return true
            }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try root.setResourceValues(values)
            return true
        } catch {
            return false
        }
    }

    private static func write(_ data: Data, to file: URL) -> Bool {
        #if os(iOS)
        // The usual end of writing is the lock of the device. Complete protection refuses every write then; this one
        // still takes a new file, which replaces the old one, and only its reading waits for the unlock.
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUnlessOpen]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        return (try? data.write(to: file, options: options)) != nil
    }
}

/// An open sheet of New Entry.
struct OpenEntryDraft {
    weak var draft: JournalEntryDraft?
}
