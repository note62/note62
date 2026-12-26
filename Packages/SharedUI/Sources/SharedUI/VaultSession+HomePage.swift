import Foundation
import VaultKit

// The home page of a vault (docs/09): the note a window shows when the vault is opened. Nothing opens by itself
// when the last tab is closed. It is a setting of the vault (`vault.json`), so every window and device follows it.

extension VaultSession {
    #if os(macOS)
    static let platformManagesTabs = true
    #else
    static let platformManagesTabs = false
    #endif

    /// Sets the home page and writes it to `vault.json`. Returns false when the file could not be written.
    @discardableResult
    public func setHomePage(_ page: HomePage) -> Bool {
        do {
            try vault.setHomePage(page)
        } catch {
            return false
        }
        homePage = vault.loadHomePage()
        return true
    }

    /// True when the home page names a note that is not in the vault (any more): it acts as "none" then, and
    /// Settings says so.
    public var homePageIsMissing: Bool {
        guard case .note(let path) = homePage else { return false }
        return homeNotePath(path) == nil
    }

    /// The note the Home button of the ribbon opens: only a home page that names a note which exists. With no home
    /// page, a missing note or the daily note (it has its own button) there is none.
    public var homeButtonPath: String? {
        guard case .note(let path) = homePage else { return nil }
        return homeNotePath(path)
    }

    /// The Home button: opens the home note in this window (an open tab with it is activated, like with any other
    /// note). Returns the path, or `nil` when there is no home note to open.
    @discardableResult
    public func openHomeNote() -> String? {
        guard let path = homeButtonPath else { return nil }
        open(path)
        return path
    }

    /// Reads the home page again from `vault.json` (another window or device may have changed it).
    func refreshHomePage() {
        let current = vault.loadHomePage()
        if current != homePage { homePage = current }
    }

    /// `path` when it is a note that can be opened as the home page (a locked note is not opened without a request,
    /// a note being moved to the trash or locked is not opened at all).
    func homeNotePath(_ path: String) -> String? {
        guard let item = root.item(at: path), item.opensInEditor, !item.isLocked, !isHeldByMove(item.id)
        else { return nil }
        return item.id
    }

    /// The home page follows notes that were renamed or moved (a folder with them).
    func remapHomePage(_ moves: [(from: String, to: String)]) {
        let stored = vault.loadHomePage()
        guard case .note = stored else {
            homePage = stored
            return
        }
        try? vault.followHomePage(moves)
        homePage = vault.loadHomePage()
    }

    /// The path of the note the home page opens, or `nil` when there is none (no home page, the note is gone,
    /// the daily notes are off or the daily note cannot be made). The daily note is created when it is missing.
    func homePagePath() async -> String? {
        refreshHomePage()
        switch homePage {
        case .none:
            return nil
        case .note(let path):
            return homeNotePath(path)
        case .dailyNote:
            guard dailyNotesEnabled, let path = await openDailyNote(reveal: false), !isLockedPath(path),
                !isHeldByMove(path)
            else {
                return nil
            }
            return path
        }
    }

    /// When the vault was opened: the home page becomes the active tab (an open tab with it is only activated), and
    /// the restored tabs stay (so it does not take over a restored temporary tab). Only where a window fills itself (the Mac); `homeStartTask` lets a test wait for it.
    func openHomePageOnStart() {
        guard managesTabs, homePage != .none else { return }
        homeStartTask?.cancel()
        homeStartTask = Task { [weak self] in
            guard let self, let path = await homePagePath(), !isStopped, !Task.isCancelled else { return }
            open(path, inNewTab: tabShowing(path) == nil && tabs.contains(where: \.isTemporary))
        }
    }
}
