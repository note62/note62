import EditorKit
import Foundation
import IndexKit
import LockKit
import MarkdownKit
import VaultKit

// Links in the editor of a `VaultSession` (docs/02, docs/03): suggestions for `[[`, ⌘-click, and the state of the
// links for the underline. Links are resolved from the tree and the aliases of the index; the text of a locked
// note is never read here (docs/16), only its name is known.

extension VaultSession {
    // MARK: - Wiring

    /// Gives the editor of `note` what it needs to suggest, open and underline links.
    func connectLinks(of note: OpenNote) {
        let path = note.path
        let editor = note.editor
        editor.linkStateProvider = { [weak self] link in self?.linkState(of: link, from: path) ?? .resolved }
        editor.linkOpener = { [weak self] link, inNewTab in
            self?.openLink(link, from: path, inNewTab: inNewTab) ?? false
        }
        editor.tagOpener = { [weak self] name in self?.tagOpener?(name) }
        editor.suggestionProvider = { [weak self] context in
            self?.linkSuggestions(for: context, from: path) ?? []
        }
        editor.deferredSuggestionProvider = { [weak self] context in self?.linkSuggestionJob(for: context) }
        editor.tagProvider = { [weak self] in self?.editorTags ?? [] }
        editor.badgeProvider = { [weak self] in self?.editorBadges() ?? [] }
        editor.tableHeaderProvider = { [weak self] target, isWikilink in
            self?.csvHeader(of: target, isWikilink: isWikilink, from: path)
        }
        // the slash menu offers the templates of the vault; their text is filled in like for a new note
        editor.templateProvider = { [weak self] in
            self?.templates.map { SlashTemplate(name: $0.name, path: $0.path) } ?? []
        }
        editor.templateEdit = { [weak self] templatePath, text, range in
            self?.templateEdit(
                at: templatePath, into: text, over: range,
                noteTitle: LockedNoteName.stem(VaultPath.name(of: path)))
        }
        editor.suggestionAccepted = { [weak self] suggestion in
            guard suggestion.kind == .create else { return }
            self?.createLinkedNote(named: suggestion.insertText, besides: path)
        }
        editor.linkStatesDidChange()
    }

    /// The edit that inserts the template at `path` into `text`: variables filled in (`{{title}}` is the name of the
    /// note without its extension, as for a new note), `folder:` left out, the rest as `TemplateInsertion` says.
    /// `nil` when the template cannot be read.
    func templateEdit(at path: String, into text: String, over range: NSRange, noteTitle: String) -> TextEdit? {
        guard let source = try? vault.readNote(at: path) else { return nil }
        let moment = now()
        let rendered = NoteTemplate.render(
            NoteText.withLineFeeds(source), title: noteTitle, date: moment, now: moment, settings: settings)
        return TemplateInsertion.edit(inserting: rendered, into: text, selection: range)
    }

    /// The index has new content: aliases and titles are read again.
    func indexDidChange() {
        refreshOpenView()
        guard let index else { return }
        refreshTaskCounts()
        refreshHabits()
        // One read runs at a time; a change that comes meanwhile only asks the running one to read again, so
        // at most two reads exist however fast the changes come, and `waitForIndex()` waits for the last one.
        guard enrichmentJob.linkAliases == nil else {
            enrichmentJob.linkAliasesAgain = true
            return
        }
        enrichmentJob.linkAliases = Task { [weak self] in
            repeat {
                guard let self, !Task.isCancelled, !isStopped else { break }
                enrichmentJob.linkAliasesAgain = false
                await readAliases(index: index)
            } while self?.enrichmentJob.linkAliasesAgain == true
            self?.enrichmentJob.linkAliases = nil
        }
    }

    private func readAliases(index: VaultIndex) async {
        let notes = (try? await index.notes()) ?? []
        indexedNotes = notes
        var aliases: [String: [String]] = [:]
        var names = Set<String>()
        for note in notes {
            for alias in Self.aliases(inFrontmatter: note.frontmatterJSON) {
                names.insert(alias)
                aliases[VaultPath.folded(alias), default: []].append(note.path)
            }
        }
        if aliases != linkAliases || names != linkAliasNames {
            linkAliases = aliases
            linkAliasNames = names
            linkRevision += 1
        }
        editorTags = ((try? await index.tags()) ?? []).map { EditorTag(name: $0.name, count: $0.noteCount) }
        badgeUses = (try? await index.badgeUses()) ?? []
        suggestionNamesCache = nil
        openNote?.editor.linkStatesDidChange()
    }

    var linkIndex: NoteLinkIndex {
        if let cached = linkIndexCache { return cached }
        let built = NoteLinkIndex(root: root)
        linkIndexCache = built
        return built
    }

    /// The names of the columns of the CSV file that the note `note` embeds as `target` (docs/22, "Editor"): the
    /// header of the file, `nil` when the file is not found, too big or unreadable. The same rules of access as for
    /// the embeds of the preview.
    func csvHeader(of target: String, isWikilink: Bool, from note: String) -> [String]? {
        guard
            let found = linkIndex.resolveAttachment(linkTarget: target, isWikilink: isWikilink, from: note),
            CSVEmbeds.isCSV(found.path),
            let source = DiagramEmbeds.source(found.path, vault, locks.currentSession)
        else { return nil }
        // Only the start of the file: this runs while the user types, and the header is all that is needed.
        return CSVFile.parse(String(source.prefix(64_000))).first
    }

    // MARK: - Resolving

    /// What a link in the note `note` points to: a path (with `isAmbiguous` when several notes are as near), or
    /// `nil` when it points nowhere.
    func resolve(_ link: EditorLink, from note: String) -> NoteLinkTarget? {
        linkResolver.resolve(link, from: note)
    }

    /// What resolves links: a copy that can be used off the main thread (the tree and the aliases as they are now).
    var linkResolver: LinkResolver { linkResolver(index: linkIndex) }

    /// The same with an index the caller has already made.
    func linkResolver(index: NoteLinkIndex) -> LinkResolver {
        LinkResolver(index: index, aliases: linkAliases, aliasNames: linkAliasNames)
    }

    /// `../x/a.md` written in `note`, as a path of the vault; `nil` when it leaves the vault.
    nonisolated static func relativePath(_ target: String, from note: String) -> String? {
        var parts: [String] = target.hasPrefix("/") ? [] : Array(VaultPath.components(note).dropLast())
        for part in target.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default: parts.append(String(part))
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }

    func linkState(of link: EditorLink, from note: String) -> EditorLinkState {
        guard let target = resolve(link, from: note) else { return .unresolved }
        return target.isAmbiguous ? .ambiguous : .resolved
    }

    // MARK: - ⌘-click

    /// Opens what the link points to: a note (at its heading or block when the link has one), or an attachment.
    /// `false` when it points nowhere.
    func openLink(_ link: EditorLink, from note: String, inNewTab: Bool) -> Bool {
        guard let target = resolve(link, from: note), let item = root.item(at: target.path) else { return false }
        if item.isAttachment {
            if let attachmentOpener {
                attachmentOpener(item.id)
            } else if item.attachmentKind.hasPreview {
                select(item.id)
            }
            return true
        }
        guard item.kind == .note else { return false }
        let line = isLockedPath(item.id) ? nil : targetLine(of: link, in: item.id)
        open(item.id, line: line, inNewTab: inNewTab)
        return true
    }

    /// Opens the note a link value written in a property points to (`[[Note]]`, `[[Note#Heading|alias]]` or a bare
    /// name); an address (`https://…`) is not a note. `false` when it points to no note.
    @discardableResult
    public func openLink(written value: String, inNewTab: Bool = false) -> Bool {
        guard let from = openNotePath else { return false }
        var inner = value.trimmingCharacters(in: .whitespaces)
        if inner.hasPrefix("[["), inner.hasSuffix("]]") { inner = String(inner.dropFirst(2).dropLast(2)) }
        let name =
            inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let parts = name.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let target = parts.first ?? ""
        let fragment = parts.count > 1 ? parts[1] : ""
        // The same resolver as the links in the text: file names, paths and then the aliases of the notes, and a
        // heading or block (`#^id`) is found as for a link in the text.
        let link = EditorLink(
            kind: .wikilink, range: NSRange(location: 0, length: 0), target: target,
            heading: fragment.isEmpty || fragment.hasPrefix("^") ? nil : fragment,
            blockID: fragment.hasPrefix("^") && fragment.count > 1 ? String(fragment.dropFirst()) : nil)
        guard !target.isEmpty else { return false }
        return openLink(link, from: from, inNewTab: inNewTab)
    }

    /// The 0-based line of the heading or block a link points into (nothing for a link to the whole note), in the
    /// editor text of the open note or in the file.
    func targetLine(of link: EditorLink, in path: String) -> NoteLine? {
        guard link.heading != nil || link.blockID != nil else { return nil }
        guard let (text, inEditor) = noteText(path) else { return nil }
        let document = MarkdownDocument(text)
        var line: Int?
        if let heading = link.heading {
            let wanted = Self.foldHeading(heading)
            line = document.headings.first { Self.foldHeading($0.text) == wanted }?.location.line
        } else if let block = link.blockID {
            line = document.blockIDs.first { $0.id == block }?.location.line
        }
        return line.map { inEditor ? .editor(EditorLine($0)) : .disk(DiskLine($0)) }
    }

    private nonisolated static func foldHeading(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased().trimmingCharacters(in: .whitespaces)
    }

    /// The current text of a note: the editor's when it is open (`inEditor`), else the file's. Never a locked note.
    private func noteText(_ path: String) -> (text: String, inEditor: Bool)? {
        guard !isLockedPath(path) else { return nil }
        if let open = openNote, VaultPath.normalized(open.path) == VaultPath.normalized(path) {
            return (open.text, true)
        }
        return (try? vault.readNote(at: path)).map { ($0, false) }
    }

    // MARK: - Suggestions

    /// How many suggestions the list shows at most.
    nonisolated static let suggestionLimit = 30

    func linkSuggestions(for context: LinkCompletionContext, from note: String) -> [LinkSuggestion] {
        switch context.stage {
        case .note:
            return noteSuggestions(for: context)
        case .heading(let name):
            return headingSuggestions(of: name, query: context.query, from: note)
        case .block(let name):
            return blockSuggestions(of: name, query: context.query, from: note)
        case .recurrence, .tag, .slash, .calloutClass, .tableDirective, .badge:
            // suggested by the editor itself (`every …`, tags from `tagProvider`, the slash menu, callout classes)
            return []
        }
    }

    /// The names for `[[` and `![[` as the tree and the index are now.
    private var suggestionNames: LinkSuggestionNames {
        if let cached = suggestionNamesCache { return cached }
        let built = LinkSuggestionNames(tree: root, indexed: indexedNotes)
        suggestionNamesCache = built
        return built
    }

    private func noteSuggestions(for context: LinkCompletionContext) -> [LinkSuggestion] {
        linkSuggestionJob(for: context)?() ?? []
    }

    /// The suggestions of notes (and of files for `![[`) as a job that can run off the main thread; `nil` for the
    /// other stages, which read a file of the vault.
    func linkSuggestionJob(for context: LinkCompletionContext) -> (@Sendable () -> [LinkSuggestion])? {
        guard case .note = context.stage else { return nil }
        let query = context.query.trimmingCharacters(in: .whitespaces)
        let newName = Self.fileName(forTitle: query)
        let create =
            query.isEmpty || newName.isEmpty || context.isEmbed
            ? nil : LinkSuggestion(kind: .create, title: createNoteSuggestionTitle(newName), insertText: newName)
        let names = suggestionNames
        let isEmbed = context.isEmbed
        return { names.suggestions(query: query, isEmbed: isEmbed, create: create, limit: Self.suggestionLimit) }
    }

    private func headingSuggestions(of name: String, query: String, from note: String) -> [LinkSuggestion] {
        guard let text = suggestionText(of: name, from: note) else { return [] }
        let words = FuzzyMatcher.words(query)
        var seen = Set<String>()
        return MarkdownDocument(text).headings.compactMap { heading -> LinkSuggestion? in
            let title = heading.text.trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty, !title.contains("#"), !title.contains("]"), !title.contains("|"),
                seen.insert(title).inserted, FuzzyMatcher.score(words: words, in: title) != nil
            else { return nil }
            return LinkSuggestion(kind: .heading, title: title, detail: "H\(heading.level)")
        }.prefix(Self.suggestionLimit).map { $0 }
    }

    private func blockSuggestions(of name: String, query: String, from note: String) -> [LinkSuggestion] {
        guard let text = suggestionText(of: name, from: note) else { return [] }
        let document = MarkdownDocument(text)
        let words = FuzzyMatcher.words(query)
        return document.blockIDs.compactMap { block -> LinkSuggestion? in
            let line = document.lineText(block.blockLines.lowerBound).trimmingCharacters(in: .whitespaces)
            let shown = String(line.prefix(60))
            guard FuzzyMatcher.score(words: words, in: block.id + " " + shown) != nil else { return nil }
            return LinkSuggestion(kind: .block, title: "^" + block.id, detail: shown, insertText: block.id)
        }.prefix(Self.suggestionLimit).map { $0 }
    }

    /// The text of the note a `[[Name#` points to (this note for an empty name). `nil` for a locked note.
    private func suggestionText(of name: String, from note: String) -> String? {
        let link = EditorLink(kind: .wikilink, range: NSRange(location: 0, length: 0), target: name)
        guard let target = resolve(link, from: note), root.item(at: target.path)?.kind == .note else { return nil }
        return noteText(target.path)?.text
    }

    // MARK: - Create

    /// A note for a link to a note that does not exist yet: an empty note beside the note with the link.
    func createLinkedNote(named name: String, besides note: String) {
        let vault = vault
        let folder = VaultPath.parent(of: note)
        // Beside a note in a locked folder the new note is locked too (never plain text, nothing without the keys).
        guard let key = keyToCreate(in: folder) else { return }
        Task { [weak self] in
            let path = await OffMain.job {
                Self.writeNewNote(vault: vault, name: name, folder: folder, text: "", key: key)
            }.value
            guard let path, let self else { return }
            await handle([.changed(path)])
        }
    }
}
