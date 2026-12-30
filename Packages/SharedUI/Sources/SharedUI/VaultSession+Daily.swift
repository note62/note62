import EditorKit
import Foundation
import IndexKit
import LockKit
import VaultKit

/// A template of the vault: a note in the templates folder.
public struct TemplateItem: Identifiable, Hashable, Sendable {
    /// Vault path of the template note.
    public let path: String
    /// The name shown in menus (the file name without the extension).
    public let name: String

    public var id: String { path }
}

/// Daily notes and notes from templates (docs/03).
extension VaultSession {
    // MARK: Templates

    /// The templates of the vault, by name: the notes in the templates folder (subfolders included).
    public var templates: [TemplateItem] {
        guard let folder = root.item(at: settings.templatesFolder), folder.isFolder else { return [] }
        var found: [TemplateItem] = []
        func collect(_ item: TreeItem) {
            for child in item.children {
                if child.isFolder {
                    collect(child)
                } else if child.kind == .note {
                    found.append(TemplateItem(path: child.id, name: child.displayName))
                }
            }
        }
        collect(folder)
        return found.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// Whether the note at `path` can be saved as a template: a Markdown note that is not protected. The text of a
    /// protected note (or of a note in a protected folder) is never written beside it unprotected.
    public func canSaveAsTemplate(_ path: String) -> Bool {
        guard let item = root.item(at: path), item.kind == .note, !item.isLocked,
            !isInLockedFolder(VaultPath.parent(of: path)), !isProtectionUnclear(of: VaultPath.parent(of: path))
        else { return false }
        return !TemplatesFolder(settings.templatesFolder, in: vault).contains(path)
    }

    /// Writes the note at `path`, as it is now, into the templates folder under `name` and opens the template.
    /// Returns its path, or `nil` when the note cannot be read or the template cannot be written.
    public func saveAsTemplate(_ path: String, named name: String) async -> String? {
        refreshLockedFolders()
        guard canSaveAsTemplate(path) else { return nil }
        // What was typed in the open note and is not on disk yet belongs to the template too: the text of the editor
        // is copied, as a save may still be under way.
        var shown: String?
        if let openNote, openNote.path == path, !openNote.hidesFrontmatter { shown = openNote.editor.text }
        let vault = vault
        var read = shown
        if read == nil { read = await OffMain.job({ try? vault.readNote(at: path) }).value }
        guard let text = read else { return nil }
        return await createNote(named: name, in: settings.templatesFolder, text: text)
    }

    /// The template a setting names: a vault path, or the name of a template (letter case is ignored).
    func resolveTemplate(_ reference: String) -> TemplateItem? {
        let all = templates
        let key = VaultPath.folded(reference)
        return all.first { VaultPath.folded($0.path) == key }
            ?? all.first { VaultPath.folded($0.name) == key }
            ?? all.first { VaultPath.folded($0.path) == VaultPath.folded(reference + ".md") }
    }

    /// Creates a note called `name` from the template at `template` and opens it, with the caret where the
    /// template puts `{{cursor}}`. The note goes to the `folder:` of the template, else to `folder`; with
    /// `folderPicked` (the user chose `folder` in its menu) it goes to `folder` whatever the template says. A number
    /// is added to the name when it is taken. Returns its path, or `nil` when the template cannot be read or the
    /// note cannot be written.
    @discardableResult
    public func createNote(fromTemplate template: String, named name: String, in folder: String = "") async -> String? {
        try? await makeNote(fromTemplate: template, named: name, in: folder).get()
    }

    /// ``createNote(fromTemplate:named:in:)`` that also says why no note was made. `text` is added as the last
    /// paragraph. `allowing` is asked about the folder the template names, before anything is written.
    public func makeNote(
        fromTemplate template: String, named name: String, in folder: String = "", folderPicked: Bool = false,
        adding text: String = "", allowing: (@Sendable (String) -> Bool)? = nil
    ) async -> Result<String, TemplateNoteFailure> {
        guard !isHeldByMove(folder) else { return .failure(.notWritten) }
        let vault = vault
        let settings = settings
        let moment = now()
        // The folder of the template is known only after it is rendered: the locked folders and the key come along.
        let marked = markedFolders
        let isUnclear = isProtectionUnclear
        if !marked.isEmpty { locks.refresh() }
        let publicKey = marked.isEmpty ? nil : try? locks.publicKey()
        let result = await OffMain.job { () -> Result<(path: String, line: Int?), TemplateNoteFailure> in
            guard let source = try? vault.readNote(at: template) else {
                return .failure(.unreadableTemplate(template))
            }
            let rendered = NoteTemplate.render(source, title: name, date: moment, now: moment, settings: settings)
            if !folderPicked, let named = rendered.folder, let allowing, !allowing(named) {
                return .failure(.folderNotAllowed)
            }
            let target = folderPicked ? folder : rendered.folder ?? folder
            var key: LockPublicKey?
            if LockedFolderStorage.isLocked(folder: target, among: marked) {
                guard let publicKey, publicKey.suite.isSupportedHere else { return .failure(.keysUnavailable) }
                key = publicKey
            } else if isUnclear, !VaultPath.components(target).isEmpty {
                return .failure(.protectionUnclear)
            }
            let id = UUID()
            let filled =
                text.isEmpty ? rendered.text : QuickCapture.appending(text, to: rendered.text, asParagraph: true)
            guard
                let path = Self.writeNewNote(
                    vault: vault, name: name, folder: target, text: filled, key: key, id: id)
            else { return .failure(.notWritten) }
            let line = rendered.cursorLine.map { StableNoteID.line($0, inNewNote: rendered.text, id: id) }
            return .success((path, line))
        }.value
        switch result {
        case .failure(let failure):
            return .failure(failure)
        case .success(let note):
            await handle([.changed(note.path)])
            openCreated(
                note.path, line: note.line.map { .disk(DiskLine($0)) },
                caret: note.line.map { .line(DiskLine($0)) } ?? .end)
            return .success(note.path)
        }
    }

    // MARK: Daily notes

    /// The folder roles changed (Settings, a move of a folder, `vault.json` from outside): the daily folder and the
    /// switch of the daily notes follow them. The roles of the vault are the one source of truth.
    public func folderRolesDidChange() {
        vault.refreshFolderRoles(replayingMoves: false)
        applyFolderRoles(to: loadedSettings)
    }

    /// Follows `vault.json` (the roles, "Don't use") and `settings.json` when they change outside this window: another
    /// window or a synchronized device. The vault watcher never reports `.note62/`, so the file is read at an interval off the
    /// main thread (like the saved views); only a change reaches the main thread.
    func startFolderRolesWatch(
        interval: Duration = .seconds(2),
        read readSettings: @escaping @Sendable (Vault) async -> VaultSettings? = {
            VaultSettings.loadIfAvailable(from: $0)
        }
    ) {
        folderRolesWatch.task?.cancel()
        let vault = vault
        folderRolesWatch.task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                let saves = settingsSaves
                let (read, journals) = await Task.detached(priority: .utility) {
                    vault.refreshFolderRoles()
                    return (await readSettings(vault), JournalStore(vault: vault).marks())
                }.value
                // `settings.json` changes outside this window too (the templates, #1093). A file that is not
                // downloaded says nothing, and neither does a read that this window has saved over meanwhile: what
                // is loaded stays. Nothing is set when nothing changed, so observers are not woken every interval.
                let current = saves == settingsSaves ? read : nil
                applyFolderRoles(to: current ?? loadedSettings)
                followJournals(journals)
                refreshHomePage()
                // The watcher does not report the marks either: one that was asked for may be here.
                if !protection.marks.isComplete { refreshLockedFolders() }
            }
        }
    }

    func stopFolderRolesWatch() {
        folderRolesWatch.task?.cancel()
        folderRolesWatch.task = nil
    }

    func applyFolderRoles(to loaded: VaultSettings) {
        loadedSettings = loaded
        var resolved = vault.resolvingFolderRoles(loaded)
        resolved.templatesFolder = TemplatesFolder(resolved.templatesFolder, in: vault).path
        let templatesMoved = resolved.templatesFolder != settings.templatesFolder
        if resolved != settings { settings = resolved }
        let enabled = !vault.folderRoles.isUnused(.journal)
        if enabled != dailyNotesEnabled { dailyNotesEnabled = enabled }
        followFolderRoles()
        // The tasks of the archive and of the folders "Tasks only in notes" stay out of the overviews: another folder
        // (or none) changes what they hold. The index reads the roles itself, so the views, the counts and the tags
        // only have to read again.
        let archive = vault.folderRoles[.archive]
        let local = vault.folderRoles.localTaskFolders
        if archive != enrichmentJob.archiveFolder || local != enrichmentJob.localTaskFolders {
            enrichmentJob.archiveFolder = archive
            enrichmentJob.localTaskFolders = local
            indexRevision += 1
        } else if templatesMoved {
            // The tasks of the templates are left out too.
            indexRevision += 1
        }
    }

    /// Opens the daily note of `date` (today by default) and creates it when it does not exist yet: from the
    /// template of the daily notes (`dailyTemplate` in the settings), else with the date as a heading. Returns
    /// the path of the note, or `nil` when it cannot be created. With `reveal` off the note is only made sure of,
    /// not opened. With `forWriting` off (the app brings the place back after a restart) the note opens without the
    /// caret and the keyboard, also when it is made now or today's note opens to be written in (`PlatformAbilities`).
    @discardableResult
    public func openDailyNote(for date: Date? = nil, reveal: Bool = true, forWriting: Bool = true) async -> String? {
        vault.refreshFolderRoles(replayingMoves: false)
        applyFolderRoles(to: loadedSettings)
        guard dailyNotesEnabled else { return nil }
        // A note that was just created is opened to be written in: the editor, with the caret in place. So is
        // today's note where the platform says so, with the caret at its end.
        let writesInExisting = forWriting && date == nil && abilities.writesInToday
        let show: (String, CaretTarget?) -> Void = { [self] path, caret in
            guard reveal else { return }
            guard forWriting, let caret = caret ?? (writesInExisting ? .end : nil) else { return open(path) }
            openCreated(path, caret: caret, plainly: true)
        }
        let moment = now()
        let day = date ?? moment
        let path = DailyNote.path(for: day, settings: settings)
        if root.item(at: path)?.kind == .note {
            show(path, nil)
            return path
        }
        // A locked daily note lives in `<path>.n62lock`: it is the note of the day, not a reason to create a plain one.
        let lockedPath = path + "." + LockedFile.pathExtension
        if root.item(at: lockedPath)?.kind == .note {
            show(lockedPath, nil)
            return lockedPath
        }
        guard !isHeldByMove(path) else { return nil }
        let vault = vault
        let settings = settings
        let template = settings.dailyTemplate.flatMap { resolveTemplate($0)?.path }
        // A daily note in a locked folder is written encrypted (and never as plain text without the keys).
        // Without `reveal` the caller says why there is none.
        let dailyFolder = VaultPath.parent(of: path)
        guard let dailyKey = reveal ? keyToCreate(in: dailyFolder) : keyForNewNote(in: dailyFolder) else { return nil }
        let outcome = await OffMain.job { () -> DailyOutcome in
            let title = DailyNote.title(for: day, settings: settings)
            var rendered: RenderedTemplate?
            if let template, let source = try? vault.readNote(at: template) {
                rendered = NoteTemplate.render(source, title: title, date: day, now: moment, settings: settings)
            }
            let start = DailyNoteStart.make(title: title, template: rendered, forWriting: reveal).withStableID()
            // The tree may not show a note that was just locked: the disk says.
            if FileManager.default.fileExists(atPath: vault.rootURL.path + "/" + lockedPath) { return .existedLocked }
            return Self.writeDaily(
                Data(start.text.utf8), vault: vault, path: path, key: dailyKey, caret: start.caret)
        }.value
        switch outcome {
        case .created(let caret):
            await handle([.changed(path)])
            show(path, caret)
        case .createdLocked(let caret):
            await handle([.changed(lockedPath)])
            show(lockedPath, caret)
            return lockedPath
        case .existed:
            await handle([.changed(path)])
            show(path, nil)
        case .existedLocked:
            await handle([.changed(lockedPath)])
            show(lockedPath, nil)
            return lockedPath
        case .failed:
            return nil
        }
        return path
    }

    /// Creates the daily note exclusively, encrypted when the folder is locked (`key`).
    private nonisolated static func writeDaily(
        _ plain: Data, vault: Vault, path: String, key: LockPublicKey?, caret: CaretTarget
    ) -> DailyOutcome {
        do {
            let lockedPath = path + "." + LockedFile.pathExtension
            guard let key else {
                try vault.createFile(plain, at: path)
                return .created(caret)
            }
            if FileManager.default.fileExists(atPath: vault.rootURL.path + "/" + path) { return .existed }
            do {
                try vault.createFile(try LockedFile.encrypt(plain, to: key), at: lockedPath)
            } catch VaultError.alreadyExists {
                return .existedLocked  // another window created it a moment ago
            }
            return .createdLocked(caret)
        } catch VaultError.alreadyExists {
            return .existed
        } catch {
            return .failed
        }
    }

    /// The day a step away from the day of the open note goes from: the day of the open daily note, otherwise today.
    public var dailyBaseDate: Date {
        if let path = openNotePath, let date = DailyNote.date(forPath: path, settings: settings) { return date }
        return now()
    }

    /// The day of the open note when it is a daily note (and the daily notes are on): the previous and the next
    /// day are offered for it.
    public var openDailyNoteDate: Date? {
        guard dailyNotesEnabled, let path = openNotePath else { return nil }
        return DailyNote.date(forPath: path, settings: settings)
    }

    /// Opens the daily note `days` days after (negative: before) the open daily note, or after today when
    /// another note is open.
    @discardableResult
    public func openAdjacentDailyNote(_ days: Int) async -> String? {
        await openDailyNote(for: DailyNote.day(days, from: dailyBaseDate))
    }
}

private enum DailyOutcome: Sendable {
    case created(CaretTarget)
    case createdLocked(CaretTarget)
    case existed
    case existedLocked
    case failed
}
