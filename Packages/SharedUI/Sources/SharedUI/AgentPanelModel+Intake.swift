import AgentKit
import Foundation
import IntelligenceKit
import VaultKit

/// Where an attachment of a message can come from on a device without a file panel (docs/08, docs/09).
public enum AgentAttachmentSource: Sendable, Equatable, CaseIterable {
    case library
    case camera
    case file
    /// The image on the clipboard.
    case paste
}

/// A quick action that can run now.
public struct OfferedQuickAction: Sendable, Hashable, Identifiable {
    public let action: QuickAction
    public let target: QuickActionTarget
    public var id: Self { self }
}

extension AgentPanelModel {
    /// What the composer offers to attach; empty means no button. Every agent takes some files (text files), pictures
    /// only an agent that does not refuse images, so the library, the camera and the clipboard go with it.
    public func attachmentSources(
        _ policy: AgentPlatformPolicy, hasCamera: Bool, hasPastedImage: Bool
    ) -> [AgentAttachmentSource] {
        guard hasConfiguredAgent(policy), policy.offers(backend), !recipientGone else { return [] }
        guard imageSupport != .refused else { return [.file] }
        var sources: [AgentAttachmentSource] = [.library]
        if hasCamera { sources.append(.camera) }
        sources.append(.file)
        if hasPastedImage { sources.append(.paste) }
        return sources
    }

    /// Attaches pictures that have to be loaded first (the photo library, the camera, the clipboard); they stay in
    /// memory, no copy is written. A message waits for the loading, as it waits for the conversion. A load that gives
    /// nothing is a picture that could not be read; an empty list is a cancelled choice and changes nothing.
    public func attachPhotos(_ loads: [@Sendable () async -> Data?], name: String) async {
        guard !loads.isEmpty else { return }
        pendingImageIntake += 1
        defer { pendingImageIntake -= 1 }
        var sources: [AgentImageSource] = []
        for load in loads {
            if let data = await load() { sources.append(.data(data, name: name)) }
        }
        if !sources.isEmpty { await attachImages(sources) } else { imageNotice = nil }
        if sources.count < loads.count, imageNotice == nil { reportUnreadableImage() }
    }

    /// Attaches the files of the system file picker. They are read in place, under the access the picker granted, so
    /// that the check of a protected or excluded file of the vault sees where it really is; no copy is made. A file
    /// that is in iCloud only is downloaded first. A cancelled or failed choice changes nothing.
    public func attachChosenFiles(_ result: Result<[URL], any Error>) async {
        guard case .success(let urls) = result, !urls.isEmpty else { return }
        pendingImageIntake += 1
        defer { pendingImageIntake -= 1 }
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }
        await Task.detached(priority: .userInitiated) {
            for url in urls {
                var error: NSError?
                NSFileCoordinator().coordinate(readingItemAt: url, error: &error) { _ in }
            }
        }.value
        await attachFiles(urls)
    }

    /// The quick actions to offer for the open note and the selection: the ones that can run now, with a provider
    /// the platform offers and that is set up. A locked or excluded note is offered none.
    public func offeredQuickActions(_ policy: AgentPlatformPolicy) -> [OfferedQuickAction] {
        let provider = quickActionProvider
        guard policy.offers(provider), providerChoices.contains(provider), !openNoteIsOffLimits,
            let note = context.note,
            AgentNoteAccess(vault: vault, excludedFolders: effective.excludedFolders).canUseNow(note)
        else { return [] }
        return QuickActionTarget.allCases.flatMap { target in
            QuickAction.allCases.filter { ($0.worksOnSelection || target == .note) && canRunQuickAction(on: target) }
                .map { OfferedQuickAction(action: $0, target: target) }
        }
    }
}
