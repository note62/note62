import CoreGraphics
import Foundation
import LockKit

// The photos chosen as files (Add Photos… on the Mac, docs/09). They are read into memory and wait there: no copy lies
// readable on the disk, and the originals are not needed any more.

extension JournalEntryDraft {
    /// Puts the photos into the entry. One that cannot be read or is too big is left out and ``notice`` says why.
    func add(photos files: [URL]) async {
        guard !files.isEmpty, !isWorking, let session else { return }
        let isProtected = session.isInLockedFolder(journal)
        let limit = isProtected ? LockedAttachment.maximumPlainSize : VaultSession.maxAttachmentSize
        let before = photoReading
        let reading = Task {
            // In the order in which they were chosen.
            await before?.value
            let read = await OffMain.job { files.map { Self.read($0, limit: limit) } }.value
            photosBeingRead -= 1
            if photosBeingRead == 0 { photoReading = nil }
            take(read.compactMap { try? $0.get() })
            let failures = read.compactMap { result in
                if case .failure(let failure) = result { failure } else { nil }
            }
            if !failures.isEmpty {
                notice = .photosNotAdded(failures)
            } else if case .photosNotAdded = notice {
                notice = nil
            }
        }
        photosBeingRead += 1
        photoReading = reading
        await reading.value
    }

    /// Waits for the photos that are still being read: they belong to what is written.
    func photosAreRead() async {
        while let photoReading { await photoReading.value }
    }

    private nonisolated static func read(_ file: URL, limit: Int) -> Result<Pick, AttachmentFailure> {
        do {
            let photo = JournalPhoto(
                data: try VaultSession.contents(of: file, limit: limit), fileExtension: file.pathExtension,
                name: file.deletingPathExtension().lastPathComponent)
            return .success(Pick(content: .photo(photo), preview: JournalReader.scaled(photo.data, maxPixels: 400)))
        } catch {
            return .failure(
                AttachmentFailure(name: file.lastPathComponent, message: (error as NSError).localizedDescription))
        }
    }
}

extension AttachmentFailure: Error {
    /// The message with the name of the file, for a place that shows it alone.
    var namedMessage: String {
        guard let name, !message.contains(name) else { return message }
        return "\(name): \(message)"
    }
}
