import Foundation

// Streamed text and ACP updates wait a moment and are written to `entries` in batches (see `flushInterval`).
extension AgentPanelModel {
    /// Streamed text waits a moment and is written to `entries` in batches.
    func enqueueText(_ delta: String) {
        pendingText += delta
        armFlush()
    }

    /// An update of an ACP agent waits a moment too; text that follows text is joined.
    func enqueue(_ update: PendingACPUpdate) {
        if case .text(let delta) = update, case .text(let before)? = pendingUpdates.last {
            pendingUpdates[pendingUpdates.count - 1] = .text(before + delta)
        } else {
            pendingUpdates.append(update)
        }
        armFlush()
    }

    func armFlush() {
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: Self.flushInterval)
            guard !Task.isCancelled else { return }
            self?.flushText()
        }
    }

    /// Writes what waits (text of the direct API, updates of an ACP agent) to `entries`, in the order it came.
    func flushText() {
        flushTask?.cancel()
        flushTask = nil
        if !pendingText.isEmpty {
            let delta = pendingText
            pendingText = ""
            appendAssistantText(delta)
        }
        guard !pendingUpdates.isEmpty else { return }
        let updates = pendingUpdates
        pendingUpdates = []
        updateBatches += 1
        for update in updates {
            switch update {
            case .text(let delta): appendAssistantText(delta)
            case .tool(let call): upsertToolCard(mappedToolCall(call))
            case .plan(let plan): setPlan(plan)
            case .messageBreak: startsNewMessage = true
            }
        }
    }

    func appendAssistantText(_ delta: String) {
        textUpdates += 1
        scheduleHistorySave()
        let startsNew = startsNewMessage
        startsNewMessage = false
        if !startsNew, let last = entries.indices.last, case .assistant(let text) = entries[last].kind {
            entries[last].kind = .assistant(text: text + delta)
        } else {
            append(.assistant(text: delta))
        }
    }

    /// A message of the agent outside of a turn: chunks that follow each other are one note.
    func appendAgentNote(_ text: String) {
        flushText()
        if let last = entries.indices.last, case .agentNote(let known) = entries[last].kind {
            entries[last].kind = .agentNote(text: known + text)
        } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            append(.agentNote(text: text))
        }
    }
}
