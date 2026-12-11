#if os(macOS)
import CoreServices
import Foundation

/// FSEvents watcher (macOS), one stream on the vault root with per-file events.
///
/// - Created/removed/renamed folders are reported as ``VaultChange/subtreeChanged(_:)`` (FSEvents does not
///   promise events for the descendants of a moved folder); everything else as ``VaultChange/changed(_:)``.
/// - `MustScanSubDirs`, `UserDropped`, `KernelDropped`, `RootChanged` and mount changes become
///   ``VaultChange/rescan``.
/// - Symbolic links are reported as `changed` (the consumer sees they are not files) and never followed.
final class FSEventsWatcher: VaultWatcher, @unchecked Sendable {
    private let vault: Vault
    private let latency: TimeInterval
    /// Root with symbolic links resolved: FSEvents reports real paths (`/private/var/...`, not `/var/...`).
    private let realRoot: String
    private let queue = DispatchQueue(label: "note62.vaultkit.fsevents")
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    private var sink: ChangeSink?

    init(vault: Vault, latency: TimeInterval = 0.1) {
        self.vault = vault
        self.latency = latency
        // `URL.resolvingSymlinksInPath` strips the `/private` prefix; FSEvents reports the realpath.
        if let resolved = realpath(vault.rootURL.path, nil) {
            realRoot = String(cString: resolved)
            free(resolved)
        } else {
            realRoot = vault.rootURL.path
        }
    }

    func start(_ handler: @escaping @Sendable ([VaultChange]) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        guard stream == nil else { return }
        // FSEvents happily "watches" a path that does not exist and then reports nothing useful.
        guard FileKind.of(path: realRoot) == .directory else { throw VaultError.notFound(realRoot) }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil,
            copyDescription: nil)
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer
                | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        let callback: FSEventStreamCallback = { streamRef, info, count, paths, eventFlags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FSEventsWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: CFArray.self) as? [String] ?? []
            let flagList = Array(UnsafeBufferPointer(start: eventFlags, count: count))
            watcher.process(stream: streamRef, paths: list, flags: flagList)
        }
        guard
            let created = FSEventStreamCreate(
                nil, callback, &context, [realRoot] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                latency, flags)
        else {
            throw VaultError.io(path: realRoot, message: "FSEventStreamCreate failed")
        }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            throw VaultError.io(path: realRoot, message: "FSEventStreamStart failed")
        }
        stream = created
        sink = ChangeSink(handler)
    }

    deinit { stop() }

    func stop() {
        lock.lock()
        let current = stream
        stream = nil
        let currentSink = sink
        sink = nil
        lock.unlock()
        currentSink?.close()
        guard let current else { return }
        FSEventStreamStop(current)
        FSEventStreamInvalidate(current)
        FSEventStreamRelease(current)
    }

    private func process(stream source: ConstFSEventStreamRef, paths: [String], flags: [FSEventStreamEventFlags]) {
        lock.lock()
        // A callback of a stream that was stopped (and perhaps replaced by a new one) belongs to the old run.
        let isCurrent = stream.map { UnsafeRawPointer($0) == UnsafeRawPointer(source) } ?? false
        let currentSink = isCurrent ? sink : nil
        lock.unlock()
        var changes: [VaultChange] = []
        for (path, flag) in zip(paths, flags) {
            changes += Self.changes(path: path, flags: flag, realRoot: realRoot, vault: vault)
        }
        if changes.contains(.rescan) { changes = [.rescan] }
        currentSink?.deliver(changes)
    }

    /// Maps one FSEvents event to vault changes (pure function, tested directly).
    static func changes(path: String, flags: FSEventStreamEventFlags, realRoot: String, vault: Vault) -> [VaultChange] {
        func has(_ flag: Int) -> Bool { flags & FSEventStreamEventFlags(flag) != 0 }
        let lostEvents =
            has(kFSEventStreamEventFlagMustScanSubDirs) || has(kFSEventStreamEventFlagUserDropped)
            || has(kFSEventStreamEventFlagKernelDropped) || has(kFSEventStreamEventFlagRootChanged)
            || has(kFSEventStreamEventFlagMount) || has(kFSEventStreamEventFlagUnmount)
        if lostEvents { return [.rescan] }
        guard let relative = relativePath(path, root: realRoot), !relative.isEmpty else { return [] }

        let isDirectory = has(kFSEventStreamEventFlagItemIsDir)
        let isSymlink = has(kFSEventStreamEventFlagItemIsSymlink)
        let isFile = has(kFSEventStreamEventFlagItemIsFile)
        if vault.isExcluded(relative, isDirectory: isDirectory) { return [] }

        var result: [VaultChange] = []
        if isDirectory && !isSymlink {
            let structural =
                has(kFSEventStreamEventFlagItemCreated) || has(kFSEventStreamEventFlagItemRemoved)
                || has(kFSEventStreamEventFlagItemRenamed)
            if structural { result.append(.subtreeChanged(relative)) }
            if isFile { result.append(.changed(relative)) }  // the path changed kind during the coalescing window
        } else {
            result.append(.changed(relative))
        }
        return result
    }

    /// Path below `root` by whole components compared as NFC scalars; `""` for the root itself, `nil` outside.
    static func relativePath(_ path: String, root: String) -> String? {
        let rootParts = VaultPath.components(root)
        let parts = VaultPath.components(path)
        guard parts.count >= rootParts.count,
            zip(rootParts, parts).allSatisfy({ VaultPath.folded($0) == VaultPath.folded($1) })
        else { return nil }
        return parts.dropFirst(rootParts.count).joined(separator: "/")
    }
}
#endif
