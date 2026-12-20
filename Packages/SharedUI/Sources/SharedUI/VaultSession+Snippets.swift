import Foundation

extension VaultSession {
    static func snippetsKey(vault id: UUID) -> String { "cssSnippets.enabled.\(id.uuidString)" }

    /// The names of the snippets that are on, per vault on this device. A newly found snippet is not in it, so it
    /// is off until the user turns it on.
    public var enabledSnippetNames: Set<String> {
        Set(preferences?.stringArray(forKey: Self.snippetsKey(vault: vault.id)) ?? [])
    }

    /// Turns a snippet on or off (this vault only, on this device) and applies it to the previews at once.
    public func setSnippet(_ name: String, enabled: Bool) {
        var names = enabledSnippetNames
        if enabled { names.insert(name) } else { names.remove(name) }
        preferences?.set(names.sorted(), forKey: Self.snippetsKey(vault: vault.id))
        refreshSnippets()
    }

    /// Reads `.note62/snippets` again ("Reload").
    public func refreshSnippets() {
        let root = vault.rootURL
        let enabled = enabledSnippetNames
        snippetsWatch.refreshes += 1
        let mine = snippetsWatch.refreshes
        Task { [weak self] in
            let discovered = await Task.detached(priority: .utility) { CSSSnippets.discover(in: root) }.value
            // Reads can overlap; only the newest one may set the result.
            guard let self, mine == snippetsWatch.refreshes else { return }
            applySnippets(discovered, enabled: enabled)
        }
    }

    func applySnippets(_ discovered: [CSSSnippet], enabled: Set<String>) {
        let resolved = CSSSnippets.resolve(discovered, enabled: enabled)
        if resolved.states != snippetStates { snippetStates = resolved.states }
        if resolved.css != snippetCSS {
            snippetCSS = resolved.css
            snippetRevision += 1
        }
    }

    /// The folder for the snippets, made when it is missing ("Open Snippets Folder"). `nil` when it cannot be made.
    public func snippetsFolder() -> URL? {
        let folder = CSSSnippets.folder(in: vault.rootURL)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        } catch {
            return nil
        }
    }

    /// Reads the snippets, and again when the files change on disk or the switches change in another window of the
    /// vault. The vault watcher never reports `.note62/`, so the folder is compared at an interval.
    func startSnippetsWatch(interval: Duration = .seconds(2)) {
        snippetsWatch.task?.cancel()
        refreshSnippets()
        let root = vault.rootURL
        let key = Self.snippetsKey(vault: vault.id)
        snippetsWatch.task = Task { [weak self] in
            var last: [String]?
            while !Task.isCancelled {
                let files = await Task.detached(priority: .utility) { CSSSnippets.signature(in: root) }.value
                guard let self else { return }
                let current = files + (preferences?.stringArray(forKey: key) ?? [])
                if last != nil, current != last { refreshSnippets() }
                last = current
                try? await Task.sleep(for: interval)
            }
        }
    }

    func stopSnippetsWatch() {
        snippetsWatch.task?.cancel()
        snippetsWatch.task = nil
    }
}
