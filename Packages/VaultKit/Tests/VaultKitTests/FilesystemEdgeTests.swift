import Foundation
import Testing

@testable import VaultKit

#if canImport(Darwin)
import Darwin
private let xattrName = "com.note62.test"
#else
import Glibc
private let xattrName = "user.note62.test"
#endif

private func setAttribute(_ path: String, _ value: String) -> Bool {
    let bytes = Array(value.utf8)
    #if canImport(Darwin)
    return setxattr(path, xattrName, bytes, bytes.count, 0, 0) == 0
    #else
    guard let xattr = LinuxXattr.shared else { return false }
    let descriptor = open(path, O_RDONLY)  // the helpers of VaultKit work on descriptors (`fsetxattr`)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    return xattr.set(descriptor, xattrName, bytes, bytes.count, 0) == 0
    #endif
}

private func attribute(_ path: String) -> String? {
    var buffer = [UInt8](repeating: 0, count: 256)
    #if canImport(Darwin)
    let size = getxattr(path, xattrName, &buffer, buffer.count, 0, 0)
    #else
    guard let xattr = LinuxXattr.shared else { return nil }
    let descriptor = open(path, O_RDONLY)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    let size = xattr.get(descriptor, xattrName, &buffer, buffer.count)
    #endif
    guard size >= 0 else { return nil }
    return String(bytes: buffer[0..<size], encoding: .utf8)
}

@Suite struct MetadataPreservationTests {
    @Test func atomicWriteKeepsExtendedAttributes() throws {
        try withVault { vault, folder in
            try vault.writeNote("one", to: "a.md")
            // Linux file systems without `user.` xattr support (tmpfs on older kernels): nothing to test.
            guard setAttribute(folder.path("a.md"), "tag-red") else { return }
            try vault.writeNote("two", to: "a.md")
            #expect(try vault.readNote(at: "a.md") == "two\n")
            #expect(attribute(folder.path("a.md")) == "tag-red")
        }
    }

    @Test func newFilesHaveNoAttributesAndWriteStillWorksWithoutThem() throws {
        try withVault { vault, folder in
            try vault.writeNote("fresh", to: "b.md")
            #expect(attribute(folder.path("b.md")) == nil)
            try vault.writeNote("again", to: "b.md")
            #expect(try vault.readNote(at: "b.md") == "again\n")
        }
    }
}

@Suite struct MissingRootTests {
    /// A vault whose folder is gone cannot be watched natively; `.automatic` falls back to polling, which
    /// reports `rescan` at once. A folder created at the old path is a different folder (new identity), so the
    /// vault stays refused until it is opened again.
    @Test func rootDeletedBeforeStartFallsBackToPollingAndReportsRescan() throws {
        let parent = try TempFolder("parent")
        defer { parent.cleanup() }
        try parent.mkdir("vault")
        let vault = try Vault.open(at: URL(fileURLWithPath: parent.path("vault")))
        try FileManager.default.removeItem(atPath: parent.path("vault"))
        let collector = ChangeCollector()
        let watcher = vault.makeWatcher(backend: .automatic)
        try watcher.start(collector.handler)  // must not throw: polling takes over
        defer { watcher.stop() }
        #expect(collector.waitFor(.rescan))
        try parent.mkdir("vault")
        try parent.write("vault/a.md")
        #expect(throws: VaultError.self) { try vault.scan() }
        // Reopening gives a working vault that the same fallback watches normally.
        let reopened = try Vault.open(at: URL(fileURLWithPath: parent.path("vault")))
        #expect(try reopened.scan().notes.map(\.path) == ["a.md"])
    }

    @Test func nativeWatchersRefuseAMissingRoot() throws {
        let parent = try TempFolder("parent")
        defer { parent.cleanup() }
        try parent.mkdir("vault")
        let vault = try Vault.open(at: URL(fileURLWithPath: parent.path("vault")))
        try FileManager.default.removeItem(atPath: parent.path("vault"))
        #if os(macOS)
        #expect(throws: VaultError.self) { try FSEventsWatcher(vault: vault).start { _ in } }
        #elseif os(Linux)
        #expect(throws: VaultError.self) { try InotifyWatcher(vault: vault).start { _ in } }
        #endif
        #expect(throws: VaultError.self) { try vault.makeWatcher(backend: .polling(interval: 0.1)).start { _ in } }
    }
}

#if os(Linux)
@Suite struct InvalidNameTests {
    @Test func nonUTF8FileNameIsNotDroppedSilently() throws {
        try withVault { vault, folder in
            let collector = ChangeCollector()
            let watcher = InotifyWatcher(vault: vault)
            try watcher.start(collector.handler)
            defer { watcher.stop() }
            var path = Array(folder.path("bad").utf8CString.dropLast())
            path += [0xFF, 0xFE].map { CChar(bitPattern: $0) } + [0]
            let descriptor = open(path, O_CREAT | O_WRONLY, 0o644)
            #expect(descriptor >= 0)
            close(descriptor)
            // The path cannot be expressed as a String, so the folder is reported for a rescan.
            #expect(collector.waitFor(.subtreeChanged("")))
            // The scan itself reports the file instead of crashing.
            let tree = try vault.scan()
            #expect(tree.issues.count + tree.files.count >= 1)
        }
    }
}
#endif
