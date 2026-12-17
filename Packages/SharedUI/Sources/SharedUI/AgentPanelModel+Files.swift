import AgentKit
import Foundation
import VaultKit

extension AgentPanelModel {
    /// Why the chosen agent cannot take this file, `nil` when it can (or when it is an ACP agent: what it cannot take
    /// is reported when the message goes, since its capabilities are known only after it started). The direct API
    /// takes text everywhere and PDF files only from a provider that says so; other types it does not take.
    func refusal(of file: AgentFile) -> AgentAttachmentProblem? {
        guard !backend.usesACP else { return nil }
        switch file.kind {
        case .text: return nil
        case .pdf:
            return backend == .api && provider == .anthropic ? nil : .pdfUnsupported(name: file.name)
        case .image: return backend == .api && provider == .anthropic ? nil : .imagesUnsupported
        case .other: return .typeUnsupported(name: file.name)
        }
    }

    /// Attaches the files the person pasted, dropped or chose. An image goes the way of the images (`attachImages`); a
    /// folder, a protected file, one over the limit or one the chosen agent cannot take is not attached and
    /// `imageNotice` says why. The text of the message and the other attachments stay as they are.
    public func attachFiles(_ urls: [URL]) async {
        imageNotice = nil
        let access = AgentNoteAccess(vault: vault, excludedFolders: effective.excludedFolders)
        pendingImageIntake += 1
        defer { pendingImageIntake -= 1 }
        var notice: String?
        for url in urls {
            if AgentImageIntake.isImageFile(url) {
                await attachImages([.file(url)])
                // An image the system cannot read after all (a damaged file) is a file like any other; the other
                // refusals (limits, protected file, agent) stand.
                if imageNotice != AgentImageRejection.notAnImage.message {
                    notice = imageNotice ?? notice
                    continue
                }
                imageNotice = nil
            }
            notice = await attachAsFile(url, access: access) ?? notice
        }
        imageNotice = notice
    }

    /// Attaches one file as a file; the sentence for what stopped it, `nil` when it is attached.
    private func attachAsFile(_ url: URL, access: AgentNoteAccess) async -> String? {
        do {
            let file = try await Task.detached(priority: .userInitiated) {
                try AgentFileIntake.file(from: url, access: access)
            }.value
            if let problem = refusal(of: file) { throw AgentFileRejection.problem(problem) }
            let all = AgentContext(images: imageAttachments, files: fileAttachments + [file])
            if let problem = all.attachmentProblem { throw AgentFileRejection.problem(problem) }
            fileAttachments.append(file)
            return nil
        } catch let rejection as AgentFileRejection {
            return rejection.message
        } catch {
            return AgentFileRejection.unreadable(name: url.lastPathComponent).message
        }
    }

    /// Takes an attached file off the message.
    public func removeFile(_ id: UUID) {
        fileAttachments.removeAll { $0.id == id }
        imageNotice = nil
    }

    /// The first attached file the chosen agent cannot take (the agent was changed after the file was attached).
    var firstRefusedFile: AgentAttachmentProblem? {
        fileAttachments.lazy.compactMap { self.refusal(of: $0) }.first
    }
}
