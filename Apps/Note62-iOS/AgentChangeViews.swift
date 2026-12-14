import AgentKit
import SharedUI
import SwiftUI

// What iOS shows of an agent that writes with its own tools (docs/08, "Zápis mimo Note62"). Such agents run on a
// Mac, so these are the same messages as there, without the actions: the undo of a change is offered on the Mac.

/// A note the agent changed with its own tools: what happened and why it cannot be undone here.
struct AgentFileChangeView: View {
    let change: AgentFileChange

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
            Text(change.path).font(.footnote).lineLimit(2).truncationMode(.middle)
            Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private var title: LocalizedStringKey {
        switch change.kind {
        case .created: "Created without your approval"
        case .deleted: "Deleted without your approval"
        case .modified, .changed: "Changed without your approval"
        }
    }

    private var detail: LocalizedStringKey {
        guard change.isRevertible else { return unknownReason }
        return switch change.state {
        case .pending: "You can undo this change on a Mac."
        case .undone: "Change undone"
        case .conflict: "The note changed again since. Nothing was undone."
        case .expired: "A newer turn replaced this one: the undo is not available here any more."
        case .failed: "The change could not be undone."
        }
    }

    private var unknownReason: LocalizedStringKey {
        switch change.reason {
        case .notText?:
            "The note is not UTF-8 text, so it cannot be compared. Check the note yourself: nothing can be undone here."
        case .limit?: "Too many notes to compare in detail. Check the note yourself: nothing can be undone here."
        case .incompleteSnapshot?:
            // swiftlint:disable:next line_length
            "The notes could not be read completely before the turn, so it is not known whether this note is new. Check the note yourself: nothing can be undone here."
        case .editedByYou?:
            // swiftlint:disable:next line_length
            "You saved this note from the editor during the turn as well, so the agent’s part cannot be told apart. Check the note yourself: nothing can be undone here."
        case .tooLarge?, nil: "Too large to compare. Check the note yourself: nothing can be undone here."
        }
    }
}

/// The texts of the notices about an agent that writes with its own tools. Every notice is named: a new one has to be
/// decided here, because some of them carry a warning.
enum AgentSafetyNoticeText {
    static func text(of notice: AgentNotice) -> String {
        switch notice {
        case .agentWriteRefused(let reason):
            switch reason {
            case .write:
                String(
                    localized:
                        "A write by the agent’s own tool was refused. At this permission level the agent has to propose changes in Note62."
                )
            case .readOnly:
                String(localized: "A write by the agent’s own tool was refused: the permission level is Read.")
            case .unverifiable:
                String(
                    localized:
                        // swiftlint:disable:next line_length
                        "A request of the agent was refused because Note62 cannot check what it would change. Do it yourself or ask the agent for something simpler."
                )
            case .protected:
                String(
                    localized:
                        // swiftlint:disable:next line_length
                        "A request of the agent that touches a locked note, an excluded folder or the internal folder of the vault, or whose target cannot be checked, was refused."
                )
            }
        case .agentChangesUnknown:
            String(
                localized:
                    // swiftlint:disable:next line_length
                    "The notes could not be compared after the turn, so it is not known whether the agent changed any with its own tools. Check your notes."
            )
        case .agentModeLoop:
            String(localized: "The agent kept leaving its restricted mode, so the turn was cancelled.")
        case .agentModeLeft(let restored):
            if restored {
                String(localized: "The agent left its restricted mode. Note62 put it back.")
            } else {
                String(
                    localized:
                        "The agent left its restricted mode and Note62 could not put it back. Its own tools may change notes."
                )
            }
        case .agentNotRestricted(let name):
            String(
                localized:
                    // swiftlint:disable:next line_length
                    "\(name) could not be put into a mode that does not write. Its own tools may change notes: Note62 shows such changes, and you can undo them."
            )
        case .cancelled, .outputLimit, .refusal, .foldersChanged, .notesProtected, .permissionChanged, .switchedTo,
            .noteNotSaved, .turnLimit, .onDeviceFallback, .readOnlyHistory, .freshAgentContext, .conversationDeleted,
            .recipientGone:
            ""
        }
    }
}

/// Files that changed during the turn without Note62 seeing a proposal (the agent wrote them with its own tools).
struct AgentExternalChangesView: View {
    let paths: [String]
    let rescan: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Changed without your approval", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
            Text("The agent changed these files with its own tools, not through Note62. Check them in the notes.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(paths, id: \.self) { path in
                Text(path).font(.footnote).lineLimit(2).truncationMode(.middle)
            }
            if rescan {
                Text("The list may be incomplete: more files could have changed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

/// Writes of a remote agent that the vault did not take, because the vault changed meanwhile (docs/08). Nothing was
/// overwritten.
struct AgentRemoteConflictsView: View {
    let conflicts: [AgentRemoteConflict]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Not applied: the note changed meanwhile", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.semibold)).foregroundStyle(.orange)
            Text(
                """
                The agent's change was not written because the note in the vault changed in the meantime. \
                Nothing was overwritten.
                """
            )
            .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(conflicts, id: \.path) { conflict in
                VStack(alignment: .leading, spacing: 2) {
                    Text(conflict.path).font(.footnote).lineLimit(2).truncationMode(.middle)
                    if let copy = conflict.copy {
                        Text("Agent's version, saved when the session ends: \(copy)")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if conflict.deleted {
                        Text("The agent wanted to delete this note. It was not deleted.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("The note keeps the vault's version.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}
