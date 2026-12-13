import AgentKit
import Foundation
import IntelligenceKit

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
    public func runQuickAction(_ action: QuickAction, on target: QuickActionTarget) {
        refreshContext()
        guard canRunQuickAction(on: target), let path = context.note else { return }
        // A conversation that was opened for reading only is left first: the action starts a new one.
        if viewingOnly { resetConversation(notice: nil) }
        let scope: QuickActionScope
        switch target {
        case .note: scope = .note
        case .selection: scope = .selection(context.selection?.text ?? "")
        }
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
        let request = QuickActionRequest(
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
            } catch {
                guard let self, turn == generation else { return }
                fail(error)
            }
            guard let self, turn == generation else { return }
            isRunning = false
            runTask = nil
        }
    }

    /// The name of the language of the app in English, for the prompt of `translate` ("Czech").
    private static func languageName() -> String {
        let code = Locale.current.language.languageCode?.identifier ?? "en"
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "English"
    }
}
