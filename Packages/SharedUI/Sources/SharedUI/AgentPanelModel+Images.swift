import AgentKit
import Foundation
import VaultKit

/// Whether the agent of the panel takes images (`promptCapabilities.image` of `initialize`).
public enum AgentImageSupport: Equatable, Sendable {
    /// The agent announced it takes images.
    case accepted
    /// The agent announced it does not, or the backend cannot (the direct API and the device model here).
    case refused
    /// An ACP agent that was not started yet: it announces its capabilities when the first message starts it.
    case unknown
}

extension AgentPanelModel {
    /// What the chosen agent takes. Known once the agent was started; a pasted image is accepted before that and the
    /// message that carries it fails with a clear text when the agent turns out not to take images.
    public var imageSupport: AgentImageSupport {
        switch backend {
        case .api, .onDevice: .refused
        case .acp, .remote:
            switch learnedImageSupport[backend] {
            case true?: .accepted
            case false?: .refused
            case nil: .unknown
            }
        }
    }

    /// Attaches what was pasted (clipboard image data or copied image files). What is not an image, is over the
    /// limit, is protected or does not fit is not attached and `imageNotice` says why; the text of the message and
    /// the other attachments stay as they are.
    public func attachImages(_ sources: [AgentImageSource]) async {
        imageNotice = nil
        guard imageSupport != .refused else {
            imageNotice = AgentImageRejection.unsupportedByAgent.message
            return
        }
        let access = AgentNoteAccess(vault: vault, excludedFolders: effective.excludedFolders)
        for source in sources {
            guard imageAttachments.count < AgentImage.maxCount else {
                imageNotice = AgentImageRejection.tooMany.message
                return
            }
            do {
                // Decoding and scaling a large image takes a while: not on the main actor.
                let image = try await Task.detached(priority: .userInitiated) {
                    try AgentImageIntake.image(from: source, access: access)
                }.value
                // The conversation may have ended or the agent changed while the image was being made.
                guard imageSupport != .refused else {
                    imageNotice = AgentImageRejection.unsupportedByAgent.message
                    return
                }
                guard imageAttachments.count < AgentImage.maxCount else {
                    imageNotice = AgentImageRejection.tooMany.message
                    return
                }
                imageAttachments.append(image)
            } catch let rejection as AgentImageRejection {
                imageNotice = rejection.message
            } catch {
                imageNotice = AgentImageRejection.unreadable.message
            }
        }
    }

    /// Takes an attached image off the message.
    public func removeImage(_ id: UUID) {
        imageAttachments.removeAll { $0.id == id }
        imageNotice = nil
    }
}
