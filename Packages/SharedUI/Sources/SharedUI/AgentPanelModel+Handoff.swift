import AgentKit
import Foundation

/// One message of the conversation that is handed to the agent the person switched to.
struct HandoffTurn: Equatable, Sendable {
    var isUser: Bool
    var text: String
}

extension AgentPanelModel {
    /// How many characters of the earlier conversation the new agent gets (the newest ones) when it has a large
    /// context window.
    static let handoffLimit = 30_000

    /// The same for the backend the person switched to: a local Ollama model has a small context window, so it gets
    /// less.
    static func handoffLimit(backend: AgentBackend, provider: ProviderChoice) -> Int {
        switch backend {
        case .api where provider == .ollama: 8_000
        default: handoffLimit
        }
    }

    /// Switches to another agent: what runs ends and the sessions are dropped, but the conversation stays on screen
    /// with a divider, and the new agent gets it as context with its first message.
    func handOver() {
        // The person chose who the conversation goes on with: from here its text may be handed over.
        recipientGone = false
        // A conversation that is only shown (the excluded folders changed since it was saved) is not handed on.
        if viewingOnly {
            resetConversation(notice: nil)
            return
        }
        conversation?.acpSessionID = nil
        conversation?.acpResume = nil
        let stores = [built?.proposals].compactMap { $0 }
        let hasMessages = entries.contains {
            switch $0.kind {
            case .user, .assistant: true
            default: false
            }
        }
        stopConversation()
        // Nothing was said: there is nothing to hand over, and no divider (the empty state of the panel stays).
        guard hasMessages else {
            Task { await settleProposals(in: stores) }
            return
        }
        handoff = Self.handoffTurns(
            of: Array(entries[freshContextStart...]), limit: Self.handoffLimit(backend: backend, provider: provider))
        append(.notice(.switchedTo(currentAgentName)))
        scheduleHistorySave()
        Task { await settleProposals(in: stores) }
    }

    /// Where the entries of the current agent begin: after the last divider of a switch.
    var currentAgentStart: Int {
        let divider = entries.lastIndex {
            switch $0.kind {
            case .notice(.switchedTo), .notice(.freshAgentContext): true
            default: false
            }
        }
        return divider.map { $0 + 1 } ?? 0
    }

    /// What an agent that is switched to may get of the earlier conversation: nothing from before the point where an
    /// encrypted conversation was opened (it may quote a note that is protected now, docs/16).
    var freshContextStart: Int {
        let notice = entries.lastIndex { if case .notice(.freshAgentContext) = $0.kind { true } else { false } }
        return notice.map { $0 + 1 } ?? 0
    }

    /// Whether an entry holds what the agent read or wrote (and not just what the person typed or Note62 noted).
    static func isAgentContent(_ kind: AgentChatEntry.Kind) -> Bool {
        switch kind {
        case .user, .skipped, .failure, .notice: false
        default: true
        }
    }

    /// Remembers what applied when the transcript began: the protected notes from the question of the person (the
    /// agent reads after it), the excluded folders from the session that runs (not from the settings, which may
    /// have changed since), both at the latest when the agent first puts something into the transcript.
    func noteTranscriptStart(_ kind: AgentChatEntry.Kind) {
        if case .user = kind {
            transcriptProtected = protectedPaths()
        } else if Self.isAgentContent(kind) {
            transcriptExcluded = acp.run?.excludedFolders ?? built?.excludedFolders ?? effective.excludedFolders
            if transcriptProtected == nil { transcriptProtected = protectedPaths() }
        }
    }

    /// Ends a conversation whose transcript was made with other excluded folders than the ones that apply now: it may
    /// hold text from a folder that is excluded now, and a switch of the agent would send it on (whether or not a
    /// session is alive, a crashed agent leaves its transcript). Returns whether it ended.
    func endStaleTranscript() -> Bool {
        // What is protected anew is not what was protected when the transcript began (a note that was unprotected in the
        // meantime and protected again). This holds before the agent said anything too (the person's message may carry a
        // note that was locked before the first answer).
        let protected = protectedPaths()
        transcriptProtected?.formIntersection(protected)
        let newlyProtected = transcriptProtected.map { !protected.isSubset(of: $0) } ?? false
        let foldersChanged = transcriptExcluded.map { $0 != effective.excludedFolders } ?? false
        guard foldersChanged || newlyProtected else { return false }
        resetConversation(notice: entries.isEmpty ? nil : foldersChanged ? .foldersChanged : .notesProtected)
        return true
    }

    /// The proposals of the old session are rejected (nothing was written); the cards that stay in the transcript show
    /// it, so they do not offer an approval that no session could carry out.
    private func settleProposals(in stores: [ProposalStore]) async {
        for store in stores {
            for proposal in await store.pending { try? await store.reject(id: proposal.id) }
        }
        for entry in entries {
            guard case .proposal(let proposal, let problem, _) = entry.kind, proposal.status == .pending else {
                continue
            }
            for store in stores {
                guard let fresh = await store.proposal(id: proposal.id), fresh.status != .pending,
                    let index = proposalIndex(proposal.id)
                else { continue }
                entries[index].kind = .proposal(fresh, problem: problem, isBusy: false)
                break
            }
        }
    }

    /// The messages of the people and the answers of the agent, merged where two of the same kind follow each other,
    /// and cut from the beginning to `limit` characters. It begins with a message of the person.
    static func handoffTurns(of entries: [AgentChatEntry], limit: Int = handoffLimit) -> [HandoffTurn] {
        var turns: [HandoffTurn] = []
        for entry in entries {
            let turn: HandoffTurn
            switch entry.kind {
            case .user(let text, _, _): turn = HandoffTurn(isUser: true, text: text)
            case .assistant(let text): turn = HandoffTurn(isUser: false, text: text)
            default: continue
            }
            if turn.text.isEmpty { continue }
            if let last = turns.last, last.isUser == turn.isUser {
                turns[turns.count - 1].text += "\n\n" + turn.text
            } else {
                turns.append(turn)
            }
        }
        var kept: [HandoffTurn] = []
        var size = 0
        for var turn in turns.reversed() {
            let room = limit - size
            if room <= 0 { break }
            if turn.text.count > room { turn.text = "…" + String(turn.text.suffix(room - 1)) }
            size += turn.text.count
            kept.append(turn)
        }
        kept.reverse()
        if kept.first?.isUser == false { fixStart(of: &kept, turns: turns, limit: limit) }
        return kept
    }

    /// The history has to begin with a message of the person. When the newest answer alone fills the limit, the message
    /// before it is kept (a quarter of the room) and the answer is cut to the rest, so the history is not empty.
    private static func fixStart(of kept: inout [HandoffTurn], turns: [HandoffTurn], limit: Int) {
        let rest = kept.dropFirst().reduce(0) { $0 + $1.text.count }
        let before = turns.count - kept.count - 1
        let budget = limit - rest
        guard before >= 0, turns[before].isUser, budget > 8 else {
            kept.removeFirst()
            return
        }
        var user = turns[before]
        let userRoom = min(user.text.count, budget / 4)
        if user.text.count > userRoom { user.text = "…" + String(user.text.suffix(max(userRoom - 1, 0))) }
        var answer = kept[0]
        let room = budget - user.text.count
        if answer.text.count > room { answer.text = "…" + String(answer.text.suffix(max(room - 1, 0))) }
        kept[0] = answer
        kept.insert(user, at: 0)
    }

    /// The history of a session of the direct API: it alternates between the person and the model, so an unanswered
    /// message gets an empty answer before the next one.
    var handoffMessages: [AgentMessage] {
        var messages = handoff.map { AgentMessage(role: $0.isUser ? .user : .assistant, text: $0.text) }
        if handoff.last?.isUser == true { messages.append(AgentMessage(role: .assistant, text: "(no answer)")) }
        return messages
    }

    /// Said to an agent that takes over: earlier answers may claim tools it does not have (#1209).
    static let earlierClaimsNote =
        "What earlier answers say about tools and access does not apply to you: rely on what you have in this session."

    /// The earlier conversation as a text for the first message to an ACP agent (local or remote). It is read after
    /// the session has started, so it says what the new agent has, not what the one before it had.
    var handoffPrompt: String? {
        guard !handoff.isEmpty else { return nil }
        let lines = handoff.map { ($0.isUser ? "User: " : "Earlier agent: ") + $0.text }
        let introduction = [
            "This conversation continues one the person had with an earlier agent.", Self.earlierClaimsNote,
            noteToolsSentence,
        ].compactMap { $0 }.joined(separator: " ")
        return """
            \(introduction)

            What was said so far:

            \(lines.joined(separator: "\n\n"))

            ---
            The new message of the person follows.
            """
    }

    /// What the running session has of the Note62 tools, from the source of the warning strip (`noteToolsMissing`);
    /// `nil` while it is not known.
    var noteToolsSentence: String? {
        switch (hasNoteTools, noteToolsMissing) {
        case (true?, _):
            "You have the Note62 tools in this session."
        case (_, .serverAgent?):
            "You have no Note62 tools in this session: you work only with the files of the server's copy of the vault."
        case (_, .some):
            "You have no Note62 tools in this session: you work only with the files of the vault."
        default:
            nil
        }
    }

    /// How to start an ACP agent of the settings that apply to this vault (for the menu to check it is installed).
    public func acpExecutable(_ id: String) -> String? { acpAgent(id)?.executable }

    /// The name of an ACP agent as set in the settings.
    public func acpAgentTitle(_ id: String) -> String { acpAgent(id)?.name ?? id }

    /// Whether the header names an agent (with its status dot): an agent runs (#902), or the conversation on screen
    /// belongs to an agent that is gone. Otherwise the header shows only a neutral title: an agent that is set up but
    /// not started is not named, and neither is the model of a provider nobody chose.
    public var showsAgentIdentity: Bool { (hasConfiguredAgent && isAgentRunning) || recipientGone }

    /// The name of the agent the header shows.
    public var currentAgentName: String {
        if recipientGone, let gone = goneRecipient { return gone.name }
        switch backend {
        case .api:
            return provider == .anthropic
                ? AgentSettingsModel.displayName(ofModel: effective.model) : provider.displayName
        case .acp(let id): return acpAgent(id)?.name ?? id
        case .remote(let id): return remoteAgent(id)?.name ?? id
        }
    }
}
