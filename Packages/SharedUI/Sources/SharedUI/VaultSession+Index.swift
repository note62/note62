import EditorKit
import Foundation
import IndexKit
import LockKit
import VaultKit

// Search index, quick open and new notes of a `VaultSession`.

extension VaultSession {
    /// Opens the index in the background, brings it up to date and keeps it current from the watcher events.
    func startIndexing() {
        guard indexLocation != .none, indexTask == nil else { return }
        indexState = .building
        startDayWatch()
        let vault = vault
        let location = indexLocation
        let (stream, continuation) = AsyncStream<[VaultChange]>.makeStream()
        indexEvents = continuation
        indexTask = Task { [weak self] in
            let opened = await OffMain.job { () -> Result<VaultIndex, IndexOpenFailure> in
                do {
                    if case .directory(let directory) = location {
                        return .success(try VaultIndex.open(vault: vault, directory: directory))
                    }
                    return .success(try VaultIndex.open(vault: vault))
                } catch {
                    return .failure(IndexOpenFailure(message: (error as NSError).localizedDescription))
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            switch opened {
            case .failure(let failure):
                indexState = .failed(failure.message)
            case .success(let index):
                let indexer = VaultIndexer(vault: vault, index: index)
                self.index = index
                self.indexer = indexer
                // Events that arrive during the first run wait in the stream and are applied after it.
                indexFollowTask = Task { [weak session = self] in
                    await indexer.follow(stream) { [weak session] result in
                        guard case .success(let report) = result, report.changedAnything else { return }
                        Task { @MainActor in
                            if report.removed > 0 { session?.scrubAfterRemoval() }
                            session?.indexRevision += 1
                            session?.scheduleEnrichment()
                        }
                    }
                }
                do {
                    let report = try await indexer.sync()
                    if report.removed > 0 { scrubAfterRemoval() }
                    indexState = .ready
                    indexRevision += 1
                    scheduleEnrichment()
                } catch is CancellationError {
                    return
                } catch {
                    indexState = .failed((error as NSError).localizedDescription)
                }
            }
        }
    }

    /// Starts the background work on top of the index (vectors for the semantic search, the text of images and
    /// PDFs, docs/17) or tells the one that runs to look again. It runs at a low priority, never on the main thread,
    /// and the search works with what is done meanwhile.
    func scheduleEnrichment() {
        guard enrichment == .system, !isStopped, let index else { return }
        if let job = enrichmentJob {
            job.again = true
            return
        }
        let vault = vault
        let job = EnrichmentJob()
        enrichmentJob = job
        isEnriching = true
        job.task = Task(priority: .utility) { [weak self] in
            // The models are loaded off the main thread; a device without them keeps the full text.
            let (embedder, extractor) = await OffMain.job {
                (SystemServices.makeEmbedder(), SystemServices.makeAttachmentExtractor())
            }.value
            guard let self, !Task.isCancelled else { return }
            self.embedder = embedder
            let enricher = IndexEnricher(vault: vault, index: index, embedder: embedder, extractor: extractor)
            repeat {
                job.again = false
                do { _ = try await enricher.run() } catch { break }
            } while job.again && !Task.isCancelled
            self.isEnriching = false
            self.enrichmentJob = nil
        }
    }

    func stopEnrichment() {
        enrichmentJob?.task.cancel()
        enrichmentJob = nil
    }

    /// A note left the index. When it may have been locked (the app locked one, or the vault has locked notes, which
    /// may have been locked by `n62` or another device), its text must go from the files of the index too (docs/16).
    /// Removing an ordinary note costs nothing more.
    func scrubAfterRemoval() {
        guard scrubWanted || Self.hasLockedNotes(root) else { return }
        scrubWanted = false
        requestScrub()
    }

    nonisolated static func hasLockedNotes(_ item: TreeItem) -> Bool {
        item.children.contains { $0.isLocked || ($0.isFolder && hasLockedNotes($0)) }
    }

    /// One scrub runs at a time; requests that come meanwhile are merged into one more run.
    func requestScrub() {
        if scrubRunning {
            scrubPending = true
            return
        }
        scrubRunning = true
        Task { [weak self] in
            repeat {
                guard let self, let index = self.index else { break }
                self.scrubPending = false
                try? await index.scrub()
                self.scrubCount += 1
            } while self?.scrubPending == true
            self?.scrubRunning = false
        }
    }

    /// Waits until the first run of the indexer is done (tests, screenshots).
    public func waitForIndex() async {
        await indexTask?.value
    }

    // MARK: Quick open

    /// The notes quick open lists: every note of the tree (always current), with the title and the aliases from
    /// the index where it knows the note.
    public func quickOpenCandidates() async -> [QuickOpenCandidate] {
        let tree = root
        let indexed = (try? await index?.notes()) ?? []
        return await OffMain.job {
            Self.candidates(tree: tree, indexed: indexed)
        }.value
    }

    nonisolated static func candidates(tree: TreeItem, indexed: [IndexedNote]) -> [QuickOpenCandidate] {
        var known: [String: IndexedNote] = [:]
        for note in indexed { known[VaultPath.normalized(note.path)] = note }
        var result: [QuickOpenCandidate] = []
        func walk(_ item: TreeItem) {
            for child in item.children {
                if child.isFolder {
                    walk(child)
                } else if child.kind == .note {
                    let match = known[VaultPath.normalized(child.id)]
                    result.append(
                        QuickOpenCandidate(
                            path: child.id, title: match?.title ?? child.displayName,
                            aliases: match.map { aliases(inFrontmatter: $0.frontmatterJSON) } ?? []))
                }
            }
        }
        walk(tree)
        return result
    }

    /// `aliases:` (or `alias:`) of the frontmatter, a list or a single value.
    nonisolated static func aliases(inFrontmatter json: String?) -> [String] {
        guard let json, let data = json.data(using: .utf8),
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return [] }
        for key in ["aliases", "alias"] {
            if let list = object[key] as? [String] { return list.filter { !$0.isEmpty } }
            if let single = object[key] as? String, !single.isEmpty { return [single] }
        }
        return []
    }

    // MARK: Opening

    /// Opens a note from quick open, a search result or a link, and shows `line` (0-based) when given. The note
    /// replaces the one in the active tab, or goes to a tab of its own with `inNewTab` (⌘Enter, ⌘-click); a
    /// note that a tab shows already is never opened twice, that tab is activated.
    public func open(_ path: String, line: Int? = nil, inNewTab: Bool = false) {
        guard root.item(at: path)?.kind == .note else { return }
        // A note that a tab shows already is not opened twice: that tab is activated and shows `line`.
        if let existing = tabShowing(path) {
            pendingReveal = line.map { (path, $0) }
            focusTab(existing, line: line)
            return
        }
        pendingReveal = line.map { (path, $0) }
        if inNewTab { insertTab() }
        reveal(path)
        applyPendingReveal(path)
    }

    func applyPendingReveal(_ path: String) {
        guard let pending = pendingReveal, VaultPath.normalized(pending.path) == VaultPath.normalized(path),
            let current = openNote, VaultPath.normalized(current.path) == VaultPath.normalized(path)
        else { return }
        pendingReveal = nil
        current.editor.reveal(line: pending.line)
    }

    func noteOpened(_ path: String) {
        let key = VaultPath.normalized(path)
        recentPaths.removeAll { VaultPath.normalized($0) == key }
        recentPaths.insert(path, at: 0)
        if recentPaths.count > 50 { recentPaths.removeLast(recentPaths.count - 50) }
        recentsStore?.save(recentPaths, vault: vault.id)
    }

    // MARK: New notes

    /// The folder a new note goes to: the selected folder, or the folder of the selected note (the vault root
    /// when nothing is selected).
    public var newNoteFolder: String {
        guard let selection, let item = root.item(at: selection) else { return "" }
        return item.isFolder ? selection : VaultPath.parent(of: selection)
    }

    /// Writes a new note named `name` (a number is added when the name is taken) into `folder` and opens it.
    /// Returns its path, or `nil` when it could not be written.
    @discardableResult
    public func createNote(named name: String, in folder: String = "", text: String = "") async -> String? {
        let vault = vault
        // A locked folder: the note is written encrypted, and never as plain text when the keys cannot be read.
        guard let key = keyForNewNote(in: folder) else { return nil }
        let path = await OffMain.job {
            Self.writeNewNote(vault: vault, name: name, folder: folder, text: text, key: key)
        }.value
        guard let path else { return nil }
        await handle([.changed(path)])
        open(path)
        return path
    }

    /// Creates a folder called `name` (a number is added when the name is taken) in `folder`, expands the folders
    /// above it and selects it. Returns its path, or `nil` when it could not be created.
    @discardableResult
    public func createFolder(named name: String, in folder: String = "") async -> String? {
        let vault = vault
        let path = await OffMain.job { () -> String? in
            let base = Self.fileName(forTitle: name)
            guard !base.isEmpty else { return nil }
            for number in 1..<1000 {
                let path = VaultPath.join(folder, number == 1 ? base : "\(base) \(number)")
                if FileManager.default.fileExists(atPath: vault.rootURL.path + "/" + path) { continue }
                return (try? vault.createDirectory(at: path)) == nil ? nil : path
            }
            return nil
        }.value
        guard let path else { return nil }
        await reload()
        reveal(path)
        return path
    }

    /// The file name of a note called `name`: characters that do not work in links or on other systems are dropped.
    nonisolated static func fileName(forTitle name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "[]#^|\\/:*?\"<>").union(.controlCharacters)
        let cleaned = name.unicodeScalars.filter { !forbidden.contains($0) }
        var result = String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines)
        while result.hasPrefix(".") { result.removeFirst() }
        return String(result.prefix(120)).trimmingCharacters(in: .whitespaces)
    }

    /// Creates the note under the first free name (`Name.md`, `Name 2.md`, ...). The file is created exclusively, so
    /// a note that another window, app or sync put there in the meantime is never replaced: the next number is tried.
    /// A locked note of the name (`Name.md.n62lock`) takes the name too.
    ///
    /// With `key` the note is written encrypted as `Name.md.n62lock` (a locked folder, docs/16); the path of that
    /// file is returned. A plain note of the name takes the name too.
    nonisolated static func writeNewNote(
        vault: Vault, name: String, folder: String, text: String, key: LockPublicKey?
    ) -> String? {
        let base = fileName(forTitle: name)
        guard !base.isEmpty else { return nil }
        let plain = Data(NoteText.normalized(text).utf8)
        let data: Data
        if let key {
            guard let encrypted = try? LockedFile.encrypt(plain, to: key) else { return nil }
            data = encrypted
        } else {
            data = plain
        }
        for number in 1..<1000 {
            let file = number == 1 ? "\(base).md" : "\(base) \(number).md"
            let path = VaultPath.join(folder, file)
            let locked = vault.rootURL.path + "/" + path + "." + LockedFile.pathExtension
            if FileManager.default.fileExists(atPath: locked) { continue }
            if key != nil, FileManager.default.fileExists(atPath: vault.rootURL.path + "/" + path) { continue }
            do {
                if key != nil {
                    try vault.createFile(data, at: path + "." + LockedFile.pathExtension)
                    return path + "." + LockedFile.pathExtension
                }
                try vault.createFile(data, at: path)
                return path
            } catch VaultError.alreadyExists {
                continue
            } catch {
                return nil
            }
        }
        return nil
    }
}

struct IndexOpenFailure: Error, Sendable {
    let message: String
}

/// Remembers the recently opened notes of a vault.
@MainActor
public protocol NoteRecentsStore: AnyObject {
    func load(vault: UUID) -> [String]
    func save(_ paths: [String], vault: UUID)
}

/// Keeps the recently opened notes in `UserDefaults`, one list per vault.
@MainActor
public final class UserDefaultsNoteRecentsStore: NoteRecentsStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load(vault: UUID) -> [String] {
        defaults.stringArray(forKey: key(vault)) ?? []
    }

    public func save(_ paths: [String], vault: UUID) {
        defaults.set(paths, forKey: key(vault))
    }

    private func key(_ vault: UUID) -> String { "notes.recent.\(vault.uuidString)" }
}

/// The slow work on top of the index that runs in the background (docs/17): vectors for the semantic search and
/// the text of images and PDFs.
public enum IndexEnrichment: Sendable, Equatable {
    /// Neither (tests, tools, platforms where it is not offered yet).
    case none
    /// With the models of the system, where there are any: everything stays on the device.
    case system
}

/// The background job of ``VaultSession/scheduleEnrichment()``: its task, and whether another run was asked for
/// while it works.
@MainActor
final class EnrichmentJob {
    var task: Task<Void, Never> = Task {}
    var again = false
}
