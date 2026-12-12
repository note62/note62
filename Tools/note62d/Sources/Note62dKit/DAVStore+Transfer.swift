import Foundation

extension DAVStore {
    /// An open file, read in pieces. The bytes are those of the version in ``entry``: a rewrite replaces the file
    /// (a new inode), the open handle keeps reading the old one.
    final class Reader: @unchecked Sendable {
        let entry: Entry
        private let handle: FileHandle
        private let queue: DispatchQueue
        private var closed = false

        init(entry: Entry, handle: FileHandle, queue: DispatchQueue) {
            self.entry = entry
            self.handle = handle
            self.queue = queue
        }

        /// The next piece (at most `length` bytes), empty at the end of the file.
        func next(_ length: Int = 256 * 1024) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    continuation.resume(
                        with: Result {
                            do {
                                return try self.handle.read(upToCount: length) ?? Data()
                            } catch {
                                throw Failure.io("read")
                            }
                        })
                }
            }
        }

        func close() {
            queue.async {
                if !self.closed {
                    self.closed = true
                    try? self.handle.close()
                }
            }
        }

        /// A reader nobody closed (the client went away before the body was written) gives its descriptor back here.
        deinit {
            if !closed { try? handle.close() }
        }
    }

    /// A file being received: the bytes go to a temporary file next to the target, which replaces it on ``commit``.
    final class Upload: @unchecked Sendable {
        let temporary: URL
        let handle: FileHandle
        let path: [String]
        var written = 0
        var finished = false

        init(temporary: URL, handle: FileHandle, path: [String]) {
            self.temporary = temporary
            self.handle = handle
            self.path = path
        }
    }
}
