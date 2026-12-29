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
        let sink = startProgressConsumer()
        indexTask = Task { [weak self] in
            let opened = await OffMain.job { () -> Result<VaultIndex, IndexOpenFailure> in
                do {
                    if case .directory(let directory) = location {
                        return .success(try VaultIndex.open(vault: vault, directory: directory))
                    }
                    return .success(try VaultIndex.open(vault: vault))
                } catch {
                    return .failure(IndexOpenFailure(message: Self.indexFailureText(error)))
                }
            }.value
            guard let self, !Task.isCancelled else { return }
            switch opened {
            case .failure(let failure):
                finishIndexProgress()
                indexState = .failed(failure.message)
                // Another try (``retryIndexing()``) may start; the views read again and show the failure.
                indexTask = nil
                indexRevision += 1
            case .success(let index):
                let indexer = VaultIndexer(vault: vault, index: index)
                self.index = index
                self.indexer = indexer
                // Opened with the search by meaning or the text of attachments off (also after a restart): what an
                // earlier run left goes.
                removeEnrichment(onlyIfLeft: true)
                startModelWarmup()
                // Events that arrive during the first run wait in the stream and are applied after it.
                // The runs for changes on the disk (a folder copied into the vault) show their progress too: the
                // events that arrive while a run goes on are applied together by the next one.
                indexFollowTask = Task { [weak session = self] in
                    await indexer.follow(
                        stream,
                        onReport: { [weak session] result in
                            Task { @MainActor in session?.indexRunDone(result, index: index) }
                        },
                        onProgress: { progress in sink.send(progress) })
                }
                do {
                    let report = try await indexer.sync(progress: { progress in sink.send(progress) })
                    if report.removed > 0 { scrubAfterRemoval() }
                    if report.attachmentTextRemoved > 0 { requestScrub() }
                    indexState = .ready
                    activity.runFailure = nil
                    finishIndexProgress()
                    await refreshIndexProblems(index: index)
                    indexRevision += 1
                    scheduleEnrichment()
                } catch is CancellationError {
                    return
                } catch {
                    if recoverIndexIfReplaced() { return }
                    finishIndexProgress()
                    indexState = .failed(Self.indexFailureText(error))
                }
            }
        }
    }

    /// The message the status bar and the search show for a failure of the index: the readable description of an
    /// ``IndexError``, never its type and number.
    nonisolated static func indexFailureText(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? (error as NSError).localizedDescription
    }

    /// A run for changes on the disk is over.
    func indexRunDone(_ result: Result<IndexReport, Error>, index: VaultIndex) {
        switch result {
        case .failure(let error):
            if recoverIndexIfReplaced() { return }
            activity.runFailure = Self.indexFailureText(error)
        case .success(let report):
            activity.runFailure = nil
            // Also when nothing changed in the counters: a deleted file that was a problem, or a problem of the
            // folder tree, changes the list without changing the report.
            Task { await refreshIndexProblems(index: index) }
            guard report.changedAnything else { return readWaitingAttachments(index: index) }
            if report.removed > 0 { scrubAfterRemoval() }
            if report.attachmentTextRemoved > 0 { requestScrub() }
            indexRevision += 1
            scheduleEnrichment()
        }
    }

    /// The embedding model of the semantic search (nil until it is loaded, where there is none and while the search by
    /// meaning is switched off).
    public internal(set) var embedder: (any TextEmbedder)? {
        get { enrichmentJob.embedder }
        set { enrichmentJob.embedder = newValue }
    }

    /// Whether the background job makes vectors and reads the text of attachments.
    public internal(set) var isEnriching: Bool {
        get { enrichmentJob.isEnriching }
        set { enrichmentJob.isEnriching = newValue }
    }

    /// Changes while the background work adds vectors and text of attachments, a few seconds apart: an open search
    /// looks again (``indexRevision`` is not used for this, other views would follow it for nothing).
    public var searchRevision: Int { enrichmentJob.searchRevision }

    /// Whether the background work is on (the setting of the app). It is the search by meaning; the text of
    /// attachments has a switch of its own (``readsAttachments``).
    public internal(set) var enrichment: IndexEnrichment {
        get { enrichmentJob.mode }
        set { enrichmentJob.mode = newValue }
    }

    /// Whether the background work has anything to do: vectors for the search by meaning, or the text of attachments.
    var runsEnrichment: Bool { enrichment == .system || readsAttachments }

    /// Starts the background work on top of the index (vectors for the semantic search, the text of images and
    /// PDFs, docs/17) or tells the one that runs to look again. It runs at a low priority, never on the main thread,
    /// and the search works with what is done meanwhile. The models are loaded once and kept while the session
    /// lives (or until the work is switched off).
    func scheduleEnrichment() {
        guard runsEnrichment, !isStopped, let index else { return }
        let job = enrichmentJob
        if job.isRunning {
            job.again = true
            return
        }
        job.isRunning = true
        isEnriching = true
        let vault = vault
        let settled = job.settle
        let wantsVectors = enrichment == .system
        let readsAttachments = readsAttachments
        let loaded = embedder
        let services = job.services
        job.task = Task(priority: .utility) { [weak self] in
            // What switching the work off left to clean up is done before anything new is written.
            await settled?.value
            if job.enricher == nil {
                // The models are loaded off the main thread; a device without them keeps the full text.
                let (embedder, extractor) = await OffMain.job {
                    (
                        wantsVectors ? loaded ?? services.makeEmbedder() : nil,
                        readsAttachments ? services.makeExtractor() : nil
                    )
                }.value
                guard let self, !Task.isCancelled else { return }
                var configuration = IndexEnricher.Configuration()
                configuration.modelWarmup = services.warmup
                job.enricher = IndexEnricher(
                    vault: vault, index: index, embedder: embedder, extractor: extractor, configuration: configuration)
                // What the device cannot do is not waiting to be done: it must not keep the status bar busy.
                job.backlogParts = (chunks: embedder != nil, attachments: extractor != nil)
                self.embedder = embedder
            }
            guard let enricher = job.enricher else { return }
            let watcher = await self?.watchEnrichmentProgress(index: index)
            repeat {
                job.again = false
                do { _ = try await enricher.run() } catch { break }
            } while job.again && !Task.isCancelled
            watcher?.cancel()
            self?.enrichmentJob.searchRevision += 1  // what the last run added
            guard let self, !Task.isCancelled else { return }
            self.activity.enrichment = nil
            self.isEnriching = false
            job.isRunning = false
        }
    }

    /// Bumps ``searchRevision`` every `interval` while the work has added something since the last look.
    /// The first look is taken before the loop starts, so a change written meanwhile is not missed.
    func watchEnrichmentProgress(index: VaultIndex, interval: Duration = .seconds(3)) async -> Task<Void, Never> {
        var last = (try? await index.enrichmentStamp()) ?? 0
        await updateEnrichmentProgress(index: index, reset: true)
        return Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { continue }
                await updateEnrichmentProgress(index: index)
                guard let stamp = try? await index.enrichmentStamp(), stamp != last else { continue }
                last = stamp
                self.enrichmentJob.searchRevision += 1
            }
        }
    }

    /// Reads how much of the background work is left, for the status bar. `reset` starts a new run of the work.
    func updateEnrichmentProgress(index: VaultIndex, reset: Bool = false) async {
        let parts = enrichmentJob.backlogParts
        guard
            let backlog = try? await index.enrichmentBacklog(chunks: parts.chunks, attachments: parts.attachments),
            !Task.isCancelled, runsEnrichment
        else { return }
        let remaining = backlog.chunks + backlog.attachments
        let total = reset ? remaining : max(remaining, activity.enrichment?.total ?? 0)
        let attachmentsTotal = reset ? backlog.attachments : (activity.enrichment?.attachmentsTotal ?? 0)
        let next =
            remaining > 0
            ? EnrichmentProgress(
                remaining: remaining, total: total, attachmentsRemaining: backlog.attachments,
                attachmentsTotal: attachmentsTotal) : nil
        if next != activity.enrichment { activity.enrichment = next }
    }

    func stopEnrichment() {
        activity.enrichment = nil
        enrichmentJob.task?.cancel()
        enrichmentJob.isRunning = false
        enrichmentJob.enricher = nil  // lets go of the models
        enrichmentJob.embedder = nil
    }

    /// Switches the search by meaning on or off while the vault is open (the setting of the app). Off stops the work
    /// at once and removes the vectors (also from the files of the index); on makes them again.
    public func setEnrichment(_ new: IndexEnrichment) {
        guard new != enrichment, !isStopped else { return }
        enrichment = new
        restartEnrichment()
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
        // The aliases are read after the index announced a change; that read may itself be replaced meanwhile.
        while let task = enrichmentJob.linkAliases {
            await task.value
            if enrichmentJob.linkAliases == task { enrichmentJob.linkAliases = nil }
        }
    }

    // MARK: Quick open

    /// The notes quick open lists: every note of the tree (always current), with the title and the aliases from
    /// the index where it knows the note.
    /// - Parameter viewedFiles: also the diagram, CSV and data files that the platform only looks at.
    public func quickOpenCandidates(viewedFiles: Bool = false) async -> [QuickOpenCandidate] {
        let tree = root
        let indexed = (try? await index?.notes()) ?? []
        return await OffMain.job {
            Self.candidates(tree: tree, indexed: indexed, viewedFiles: viewedFiles)
        }.value
    }

    nonisolated static func candidates(
        tree: TreeItem, indexed: [IndexedNote], viewedFiles: Bool = false
    ) -> [QuickOpenCandidate] {
        var known: [String: IndexedNote] = [:]
        for note in indexed { known[VaultPath.normalized(note.path)] = note }
        var result: [QuickOpenCandidate] = []
        func walk(_ item: TreeItem) {
            for child in item.children {
                if child.isFolder {
                    walk(child)
                } else if child.kind == .attachment, child.opensInEditor || (viewedFiles && child.isSourceFile) {
                    // Found by its name (with the extension); a diagram has no title, aliases or tags.
                    result.append(QuickOpenCandidate(path: child.id, title: child.displayName, aliases: []))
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

    /// Opens a note from quick open, a search result or a link, and shows `line` (0-based, of the file or of the
    /// editor text) when given. The note goes to the temporary tab (docs/09), or to a new permanent tab with
    /// `inNewTab` (⌘Enter, ⌥-click); a note that a tab shows already is never opened twice, that tab is activated.
    public func open(_ path: String, line: NoteLine? = nil, inNewTab: Bool = false) {
        if openInViewer(path) { return }
        guard root.item(at: path)?.opensInEditor == true else { return }
        if let caret = pendingCaret, VaultPath.normalized(caret.path) != VaultPath.normalized(path) {
            pendingCaret = nil
        }
        // A job of a tab of the phone that is not on screen any more: the tab keeps the note for its return.
        if let owner = OpenOwner.current, !owner.isActive() {
            owner.park(path, line)
            return
        }
        // A note that a tab shows already is not opened twice: that tab is activated and shows `line`.
        if let existing = tabShowing(path) {
            pendingReveal = line.map { (path, $0) }
            if inNewTab { keepTab(existing) }
            focusTab(existing, line: line)
            return
        }
        pendingReveal = line.map { (path, $0) }
        if inNewTab { insertTab() }
        reveal(path)
        applyPendingReveal(path)
    }

    func applyPendingReveal(_ path: String) {
        let key = VaultPath.normalized(path)
        let isOpen = openNote.map { VaultPath.normalized($0.path) == key } ?? false
        if isOpen, let caret = pendingCaret, VaultPath.normalized(caret.path) == key {
            pendingCaret = nil
            pendingReveal = nil
            openNote?.editor.placeCaret(caret.target)
            return
        }
        guard let pending = pendingReveal, VaultPath.normalized(pending.path) == VaultPath.normalized(path),
            let current = openNote, VaultPath.normalized(current.path) == VaultPath.normalized(path)
        else { return }
        pendingReveal = nil
        current.editor.reveal(line: current.editor.editorLine(pending.line))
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

    /// Writes a new note named `name` (a number is added when the name is taken) into `folder` and opens it
    /// (unless `opening` is false). Returns its path, or `nil` when it could not be written.
    @discardableResult
    public func createNote(
        named name: String, in folder: String = "", text: String = "", opening: Bool = true
    ) async -> String? {
        guard !isHeldByMove(folder) else { return nil }
        let vault = vault
        // A locked folder: the note is written encrypted, and never as plain text when the keys cannot be read.
        guard let key = keyToCreate(in: folder) else { return nil }
        let path = await OffMain.job {
            Self.writeNewNote(vault: vault, name: name, folder: folder, text: text, key: key)
        }.value
        guard let path else { return nil }
        await handle([.changed(path)])
        if opening { openCreated(path) }
        return path
    }

    /// Writes a new diagram file (`Name.mermaid` or `Name.puml`, a number is added when the name is taken) with the
    /// skeleton of the language into `folder` and opens it (docs/05). Returns its path, or `nil` when it could not be
    /// written. In a locked folder it is encrypted from the start (`Name.puml.n62lock`, docs/16).
    @discardableResult
    public func createDiagram(_ language: DiagramFile, named name: String, in folder: String = "") async -> String? {
        guard !isHeldByMove(folder), let key = keyToCreate(in: folder) else { return nil }
        let vault = vault
        let path = await OffMain.job {
            Self.writeNewDiagram(vault: vault, language: language, name: name, folder: folder, key: key)
        }.value
        guard let path else { return nil }
        await handle([.changed(path)])
        openCreated(path)
        return path
    }

    /// Creates the file under the first free name. It is created exclusively, so a file that is there already is
    /// never replaced: the next number is tried.
    nonisolated static func writeNewDiagram(
        vault: Vault, language: DiagramFile, name: String, folder: String, key: LockPublicKey? = nil
    ) -> String? {
        let base = fileName(forTitle: name)
        guard !base.isEmpty else { return nil }
        var data = Data(language.skeleton.utf8)
        if let key {
            guard let encrypted = try? LockedFile.encrypt(data, to: key) else { return nil }
            data = encrypted
        }
        for number in 1..<1000 {
            let file = (number == 1 ? base : "\(base) \(number)") + "." + language.defaultExtension
            let path = VaultPath.join(folder, file)
            let locked = LockedAttachment.protectedName(for: path)
            // The readable and the encrypted file of a name never stand side by side.
            let other = key == nil ? locked : path
            if FileManager.default.fileExists(atPath: vault.rootURL.path + "/" + other) { continue }
            do {
                try vault.createFile(data, at: key == nil ? path : locked)
                return key == nil ? path : locked
            } catch VaultError.alreadyExists {
                continue
            } catch {
                return nil
            }
        }
        return nil
    }

    /// Creates a folder called `name` (a number is added when the name is taken) in `folder`, expands the folders
    /// above it and selects it. Returns its path, or `nil` when it could not be created.
    @discardableResult
    public func createFolder(named name: String, in folder: String = "") async -> String? {
        try? await makeFolder(named: name, in: folder)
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
    /// `willWrite` gets the path and the bytes right before each try; when it throws, nothing is written.
    nonisolated static func writeNewNote(
        vault: Vault, name: String, folder: String, text: String, key: LockPublicKey?, fileExtension: String = "md",
        verbatim: Data? = nil, id: UUID = UUID(), willWrite: (String, Data) throws -> Void = { _, _ in }
    ) -> String? {
        let base = fileName(forTitle: name)
        guard !base.isEmpty else { return nil }
        // A note gets its stable ID now, a new one also for a template or a copied note (docs/02, "New notes").
        let text = verbatim == nil && fileExtension == "md" ? StableNoteID.newNote(text, id: id) : text
        // A file that is not a note is copied byte for byte (a CSV keeps the line breaks inside its quoted fields).
        let plain = verbatim ?? Data(NoteText.normalized(text).utf8)
        let data: Data
        if let key {
            guard let encrypted = try? LockedFile.encrypt(plain, to: key) else { return nil }
            data = encrypted
        } else {
            data = plain
        }
        for number in 1..<1000 {
            let file = number == 1 ? "\(base).\(fileExtension)" : "\(base) \(number).\(fileExtension)"
            let path = VaultPath.join(folder, file)
            let locked = vault.rootURL.path + "/" + path + "." + LockedFile.pathExtension
            if FileManager.default.fileExists(atPath: locked) { continue }
            if FileManager.default.fileExists(atPath: vault.rootURL.path + "/" + path) { continue }
            do {
                try willWrite(key == nil ? path : path + "." + LockedFile.pathExtension, data)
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

/// The state of the background work of ``VaultSession/scheduleEnrichment()``: what the views follow (the model, whether
/// it works), and for the job its task, whether another run was asked for while it works, the enricher with the models
/// it holds, and the clean-up that switching it off started.
@MainActor @Observable
final class EnrichmentJob {
    var embedder: (any TextEmbedder)?
    var isEnriching = false
    var mode = IndexEnrichment.none
    /// Whether the text of attachments is read (Settings › Attachments).
    var readsAttachments = false
    /// The preparation of the model that reads attachments, as this session saw it start.
    var modelState = AttachmentModelWarmup.State.idle
    var searchRevision = 0
    @ObservationIgnored var services = EnrichmentServices()
    @ObservationIgnored var task: Task<Void, Never>?
    @ObservationIgnored var again = false
    @ObservationIgnored var isRunning = false
    @ObservationIgnored var enricher: IndexEnricher?
    /// What the models of the device can do, for the backlog the status bar counts.
    @ObservationIgnored var backlogParts = (chunks: true, attachments: true)
    @ObservationIgnored var settle: Task<Void, Never>?
    /// What the status bar shows of the index work (progress of the runs, files it could not read).
    let indexActivity = IndexActivity()
    let habits = HabitStore()
    /// Further state of reads from the index that `VaultSession.swift` has no room for: the last read of the aliases
    /// and tags after a change of the index (`indexDidChange()`), and the number of the last task-count refresh.
    @ObservationIgnored var linkAliases: Task<Void, Never>?
    @ObservationIgnored var linkAliasesAgain = false
    @ObservationIgnored var taskCountsGeneration = 0
    /// The folder of the role Archive that the task overviews were last read with (docs/07, "Archiv a koš").
    @ObservationIgnored var archiveFolder: String?
    /// The folders of the role "Tasks only in notes" (docs/07); observed, because the tree marks them.
    var localTaskFolders: [String] = []
    @ObservationIgnored var taskCountsApplied = 0
    /// How many panels with the tags of tasks are on screen (`VaultSession.taskTagsDidAppear()`); the tags are read
    /// while there is at least one. The generations are for the reads, like the ones of the counts.
    @ObservationIgnored var taskTagsViewers = 0
    @ObservationIgnored var taskTagsGeneration = 0
    @ObservationIgnored var taskTagsApplied = 0
    var taskTagsShown: Bool { taskTagsViewers > 0 }
}
