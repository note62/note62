import Foundation
import VaultKit

// The "New Vault" dialog of the iPhone and iPad (#1203): the decisions of `NewVaultModel`, taken off the main thread
// and through file coordination, because the location may belong to a file provider (iCloud Drive).

extension NewVaultFileSystem {
    /// For a location a file provider may manage: the folder is made through file coordination, and a file that is
    /// only there as a placeholder counts as existing.
    public static let coordinated = NewVaultFileSystem(
        kind: { url in
            let kind = NewVaultFileSystem.live.kind(url)
            guard kind == .missing else { return kind }
            // Folders are there also before they are downloaded; a placeholder stands for a file.
            let placeholder = url.deletingLastPathComponent()
                .appendingPathComponent(CloudPlaceholder.name(for: url.lastPathComponent))
            return FileManager.default.fileExists(atPath: placeholder.path) ? .other : .missing
        },
        createFolder: { url in
            var coordination: NSError?
            var failure: (any Error)?
            NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &coordination) { target in
                do {
                    try NewVaultFileSystem.live.createFolder(target)
                } catch {
                    failure = error
                }
            }
            if let error = coordination ?? failure { throw error }
        })
}

extension NewVaultModel {
    /// ``submit()`` without blocking the main thread. The access to the location is held while the folder is made and
    /// while the bookmark of the new folder is made: the returned folder is the one the bookmark leads to, so it has
    /// an access of its own. `nil` also when the task was cancelled or the form changed meanwhile.
    public func submitInBackground(bookmarks: BookmarkService = .live) async -> NewVaultRequest? {
        guard canCreate, !isSubmitting, let location else { return nil }
        let name = trimmedName
        let createsPara = createsPara
        let target = location.appendingPathComponent(name, isDirectory: true)
        let fileSystem = fileSystem
        isSubmitting = true
        defer { isSubmitting = false }
        let (outcome, folder) = await OffMain.job { () -> (NewVaultOutcome, URL) in
            let access = SecurityScope(url: location)
            defer { withExtendedLifetime(access) {} }
            let outcome = NewVaultModel.create(target, in: fileSystem)
            return (outcome, outcome == .created ? bookmarks.reopened(target) : target)
        }.value
        guard !Task.isCancelled, self.location == location, trimmedName == name else { return nil }
        guard apply(outcome, to: target) else { return nil }
        return NewVaultRequest(folder: folder, isNew: true, createsPara: createsPara)
    }

    /// ``openExisting()`` with the folder of the bookmark, as ``submitInBackground(bookmarks:)`` returns it.
    public func openExistingInBackground(bookmarks: BookmarkService = .live) async -> NewVaultRequest? {
        guard !isSubmitting, let location, var request = openExisting() else { return nil }
        let target = request.folder
        isSubmitting = true
        defer { isSubmitting = false }
        request.folder = await OffMain.job { () -> URL in
            let access = SecurityScope(url: location)
            defer { withExtendedLifetime(access) {} }
            return bookmarks.reopened(target)
        }.value
        guard !Task.isCancelled, existing == target else { return nil }
        return request
    }
}

extension BookmarkService {
    /// `folder` as its own bookmark resolves it; `folder` itself when no bookmark can be made (opening it then says
    /// why).
    fileprivate func reopened(_ folder: URL) -> URL {
        (try? resolve(make(folder)).url) ?? folder
    }
}

extension AppModel {
    /// Opens the folder of the "New Vault" dialog: a new one with the welcome note and, when asked for, the PARA
    /// folders. The access to `location` is held until then.
    public func open(newVault request: NewVaultRequest, in location: URL?) async {
        let access = location.map { SecurityScope(url: $0) }
        defer { withExtendedLifetime(access) {} }
        await open(folder: request.folder, createWelcomeNote: request.isNew)
        // A newer request may have put another vault in the window meanwhile.
        guard request.createsPara, let vault = session?.vault,
            vault.rootURL.resolvingSymlinksInPath().path == request.folder.resolvingSymlinksInPath().path
        else { return }
        let names = ParaFolderNames.forApp
        _ = await OffMain.job { (try? vault.applyParaTemplate(names: names)) != nil }.value
    }
}
