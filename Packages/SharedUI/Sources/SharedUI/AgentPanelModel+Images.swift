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
    /// What the capability of the chosen agent was learned from: the command of a local agent, the address and the
    /// agent of a remote one. A change of the settings makes the learned capability unknown again.
    var imageEndpoint: String {
        switch backend {
        case .acp(let id):
            // The whole launch configuration: another argument or variable may start another program.
            acpAgent(id).map { agent in
                let environment = agent.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
                return ([agent.executable] + agent.arguments + environment + agent.secretVariables.sorted())
                    .joined(separator: "\u{1F}")
            } ?? ""
        case .remote:
            currentRemoteTarget().map { "\($0.address)|\($0.agentID ?? "")" } ?? ""
        case .api, .onDevice: ""
        }
    }

    /// What the chosen agent takes. Known once the agent was started; a pasted image is accepted before that and the
    /// message that carries it fails with a clear text when the agent turns out not to take images.
    public var imageSupport: AgentImageSupport {
        switch backend {
        case .api, .onDevice: .refused
        case .acp, .remote:
            // What an agent announced holds for the program or the address it was learned from: another one is unknown.
            switch learnedImageSupport[backend] {
            case let learned? where learned.endpoint == imageEndpoint: learned.supports ? .accepted : .refused
            default: .unknown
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
        pendingImageIntake += 1
        defer { pendingImageIntake -= 1 }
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
                // The limits hold for the images and the files together (their total size).
                let all = AgentContext(images: imageAttachments + [image], files: fileAttachments)
                if let problem = all.attachmentProblem {
                    imageNotice = AgentAttachmentText.message(problem)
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

    /// Tells the person that what was pasted could not be read as an image (the view found nothing it could read).
    public func reportUnreadableImage() {
        imageNotice = AgentImageRejection.unreadable.message
    }

    /// Takes an attached image off the message.
    public func removeImage(_ id: UUID) {
        imageAttachments.removeAll { $0.id == id }
        imageNotice = nil
    }
}
