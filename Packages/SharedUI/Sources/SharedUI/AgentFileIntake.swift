import AgentKit
import Foundation

/// Why a file was not attached to the message.
public enum AgentFileRejection: Error, Equatable, Sendable {
    /// A folder (only files are attached).
    case folder(name: String)
    case unreadable(name: String)
    /// A limit or a rule of the agent (`AgentAttachmentProblem`).
    case problem(AgentAttachmentProblem)

    /// The sentence the panel shows (the catalog of the app translates it).
    public var message: String {
        switch self {
        case .folder(let name): String(localized: "\(name) is a folder. Only files can be attached.")
        case .unreadable(let name): String(localized: "The file \(name) could not be read.")
        case .problem(let problem): AgentAttachmentText.message(problem)
        }
    }
}

/// The sentences for what `AgentAttachmentProblem` says, in the language of the app.
public enum AgentAttachmentText {
    public static func message(_ problem: AgentAttachmentProblem) -> String {
        switch problem {
        case .tooMany:
            String(
                localized:
                    "A message can hold up to \(AgentImage.maxCount) images and \(AgentFile.maxCount) files.")
        case .tooLarge(let name):
            String(localized: "The file \(name) is too large to attach.")
        case .totalTooLarge:
            String(localized: "The attachments are too large together.")
        case .locked(let name):
            String(localized: "The file \(name) is protected or hidden from agents and is never sent.")
        case .imagesUnsupported:
            String(
                localized:
                    "This agent does not accept images. Choose an agent that does, or describe the image in words.")
        case .pdfUnsupported(let name):
            String(localized: "This agent does not accept PDF files (\(name)). Choose an agent that does.")
        case .typeUnsupported(let name):
            String(
                localized: """
                    This agent cannot take the file \(name). Text files, images and PDF files can be attached; \
                    other types only to an agent that reads files itself.
                    """
            )
        }
    }
}

/// Reads a file the person chose, pasted or dropped and checks what does not depend on the agent (docs/08, "Přílohy
/// ve zprávě"). Pure over a file; no panel state.
public enum AgentFileIntake {
    /// - Parameters:
    ///   - access: when the vault is known, a file inside it must be one the agent may see.
    public static func file(from url: URL, access: AgentNoteAccess? = nil) throws -> AgentFile {
        let name = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        if values?.isDirectory == true { throw AgentFileRejection.folder(name: name) }
        guard access?.canSendImageFile(at: url) ?? !AgentNoteAccess.isLocked(name) else {
            throw AgentFileRejection.problem(.locked(name: name))
        }
        guard let size = values?.fileSize else { throw AgentFileRejection.unreadable(name: name) }
        // Refused before the file is read into memory.
        guard size <= AgentFile.maxBytes else { throw AgentFileRejection.problem(.tooLarge(name: name)) }
        guard let data = try? Data(contentsOf: url) else { throw AgentFileRejection.unreadable(name: name) }
        let file = AgentFile(name: name, data: data, source: url)
        if let problem = AgentContext(files: [file]).attachmentProblem { throw AgentFileRejection.problem(problem) }
        return file
    }
}
