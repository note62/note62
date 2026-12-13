import AgentKit
import Foundation
import IntelligenceKit
import VaultKit

/// What a quick action works on (docs/08, "Panel agenta").
public enum QuickActionTarget: Sendable, Hashable, CaseIterable {
    case selection
    case note
}

extension AgentPanelModel {
    /// Whether the action can run now: a note is open, nothing else runs, and for `.selection` some text is selected.
    public func canRunQuickAction(on target: QuickActionTarget) -> Bool {
        guard !isRunning, context.note != nil else { return false }
        switch target {
        case .note: return true
        case .selection:
            guard let selection = context.selection else { return false }
            return selection.path == context.note
                && !selection.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// Runs a quick action on the selection or on the open note and shows the result in the panel as an edit
    /// proposal with a diff (docs/08). Nothing is written until the user approves it.
    ///
    /// The model of the device does the work; when it cannot (system, device, Apple Intelligence, the language of the
    /// app or the length of the text), the provider of the settings does, and the panel says why.
    ///
    /// "Suggest title" makes no proposal of text, because it renames the note: the checked name goes to `onTitle`
    /// (the app opens its rename dialog with it, so nothing is renamed before the person confirms, and answers
    /// whether it did) and the panel
    /// says what was suggested. Tags and the title are those of a whole note, never of a selection.
    public func runQuickAction(
        _ action: QuickAction, on target: QuickActionTarget,
        onTitle: (@MainActor (_ path: String, _ name: String) -> Bool)? = nil
    ) {
        refreshContext()
        guard action.worksOnSelection || target == .note else { return }
        guard canRunQuickAction(on: target), let path = context.note else { return }
        leaveConversationThatCannotGoOn()
        let scope = quickScope(for: target)
        guard willSend(nil) else {
            append(.notice(.noteNotSaved))
            return
        }
        applySettings()
        let access = AgentNoteAccess(vault: vault, excludedFolders: effective.excludedFolders)
        let store = quickProposals ?? ProposalStore(vault: vault, excludedFolders: effective.excludedFolders)
        if quickProposals == nil { quickExcludedFolders = effective.excludedFolders }
        quickProposals = store
        // The fallback is the provider selected in the settings (none when that is the device model itself).
        let make = makeProvider
        let fallbackSelection = settings.selection(for: effective.provider, vault: vault.id)
        let secrets = settings.secrets
        let runner = QuickActionRunner(
            onDevice: onDevice, fallback: { make(fallbackSelection, secrets) }, locale: .current)
        let title = QuickActionText.title(action, target)
        let baseRequest = QuickActionRequest(
            action: action, scope: scope, path: path, targetLanguage: Self.languageName(), summary: title)

        cancelRequested = false
        append(
            .user(
                text: title, note: access.canUse(path) ? path : nil,
                selectionCharacters: target == .selection ? context.selection?.text.count : nil))
        let announced = runner.fallbackReason()
        if let announced { append(.notice(.onDeviceFallback(announced))) }
        isRunning = true
        let turn = generation
        runTask = Task { [weak self] in
            do {
                guard let request = await self?.prepared(baseRequest, access: access) else { return }
                if action == .suggestTitle {
                    let suggestion = try await runner.suggestTitle(request, proposals: store)
                    guard let self, turn == generation else { return }
                    show(suggestion, announced: announced, path: path, onTitle: onTitle)
                } else {
                    let outcome = try await runner.run(request, proposals: store)
                    guard let self else { return }
                    guard turn == generation else {
                        try? await store.reject(id: outcome.proposal.id)
                        return
                    }
                    if announced == nil, let late = outcome.fallback {
                        append(.notice(.onDeviceFallback(late)))
                    }
                    append(.proposal(outcome.proposal, problem: nil, isBusy: false))
                }
            } catch {
                guard let self, turn == generation else { return }
                fail(error)
            }
            guard let self, turn == generation else { return }
            isRunning = false
            runTask = nil
        }
    }

    private func quickScope(for target: QuickActionTarget) -> QuickActionScope {
        switch target {
        case .note: .note
        case .selection: .selection(context.selection?.text ?? "")
        }
    }

    /// The request with what the action needs from the vault: the tags it may choose from, or the names that are taken.
    private func prepared(_ request: QuickActionRequest, access: AgentNoteAccess) async -> QuickActionRequest {
        var request = request
        switch request.action {
        case .suggestTags: request.knownTags = await knownTags(access: access)
        case .suggestTitle: request.existingNames = await Self.siblingNames(in: vault, of: request.path)
        default: break
        }
        return request
    }

    /// Says what was suggested and hands the name to the app, which asks before it renames the note.
    private func show(
        _ suggestion: TitleSuggestion, announced: QuickActionFallback?, path: String,
        onTitle: (@MainActor (_ path: String, _ name: String) -> Bool)?
    ) {
        if announced == nil, let late = suggestion.fallback { append(.notice(.onDeviceFallback(late))) }
        // The dialog opens before the panel says so; when it cannot (a locked note), the panel does not promise it.
        let opened = onTitle?(path, suggestion.name) ?? false
        append(
            .assistant(
                text: opened
                    ? QuickActionText.titleSuggested(suggestion.name)
                    : QuickActionText.titleNotRenamable(suggestion.name)))
    }

    /// The tags of the vault the agent may see, the most used first. A tag counts only when a note that the agent may
    /// use has it: the names of tags go to the model, and to the provider of the settings when the device cannot
    /// work, so the tags of locked notes and of folders excluded from the agent stay out.
    private func knownTags(access: AgentNoteAccess) async -> [String] {
        guard let index = indexProvider(), let uses = try? await index.tagUses() else { return [] }
        // One row for each note and tag. The index lags behind the disk, so a note that was locked meanwhile may still
        // be there with its old plain record: `canUseNow` asks the disk (a plain file, no locked twin), and only the
        // notes it accepts count, with the tags and the spelling they give. Off the main thread: it opens files.
        let paths = Array(Set(uses.map(\.path)))
        let allowed = await OffMain.job { () -> Set<String> in Set(paths.filter { access.canUseNow($0) }) }.value
        var notes: [String: Int] = [:]
        var spellings: [String: [String: Int]] = [:]
        for use in uses where allowed.contains(use.path) {
            notes[use.tag, default: 0] += 1
            spellings[use.tag, default: [:]][use.name, default: 0] += 1
        }
        let ordered = notes.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
        return ordered.prefix(150).map { tag, _ in
            spellings[tag]?.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? tag
        }
    }

    /// The names (without `.md`) of the notes in the folder of `path`, locked ones too: a locked note takes its name.
    /// Used only to avoid a name that is taken; they are never sent to a model.
    nonisolated private static func siblingNames(in vault: Vault, of path: String) async -> Set<String> {
        let folder = VaultPath.parent(of: path)
        return await OffMain.job { () -> Set<String> in
            guard let url = folder.isEmpty ? vault.rootURL : try? vault.url(for: folder),
                let files = try? FileManager.default.contentsOfDirectory(atPath: url.path)
            else { return [] }
            var names = Set<String>()
            for file in files where !file.hasPrefix(".") {
                let lower = file.lowercased()
                if lower.hasSuffix(".md.n62lock") {
                    names.insert(String(file.dropLast(".md.n62lock".count)))
                } else if lower.hasSuffix(".md") {
                    names.insert(String(file.dropLast(3)))
                }
            }
            return names
        }.value
    }

    /// The name of the language of the app in English, for the prompt of `translate` ("Czech").
    private static func languageName() -> String {
        let code = Locale.current.language.languageCode?.identifier ?? "en"
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "English"
    }
}
