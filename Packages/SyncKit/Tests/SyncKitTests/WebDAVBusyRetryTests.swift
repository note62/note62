import Foundation
import Testing

@testable import SyncKit

/// A server that is busy (`503` with `Retry-After`, ADR 0008) is asked again a little later; the pauses are injected,
/// so nothing here waits.
struct WebDAVBusyRetryTests {
    private final class Script: WebDAVTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [WebDAVResponse]
        private(set) var requests = 0
        private(set) var pauses: [TimeInterval] = []

        init(_ answers: [WebDAVResponse]) { self.answers = answers }

        func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
            lock.withLock {
                requests += 1
                return answers.count > 1 ? answers.removeFirst() : answers[0]
            }
        }

        func pause(_ seconds: TimeInterval) { lock.withLock { pauses.append(seconds) } }
        var recorded: [TimeInterval] { lock.withLock { pauses } }
        var count: Int { lock.withLock { requests } }
    }

    private func session(_ script: Script) -> WebDAVSession {
        WebDAVSession(
            baseURL: URL(string: "https://host/dav/")!, credentials: StaticCredentialProvider(nil), transport: script,
            sleep: { script.pause($0) })
    }

    private func busy(_ retryAfter: String? = "2") -> WebDAVResponse {
        WebDAVResponse(status: 503, headers: retryAfter.map { ["retry-after": $0] } ?? [:])
    }

    @Test func aBusyServerIsAskedAgainAfterThePauseItNames() async throws {
        let script = Script([busy(), busy(), WebDAVResponse(status: 204)])
        let response = try await session(script).send("PUT", "a.md", body: Data("x".utf8))
        #expect(response.status == 204)
        #expect(script.count == 3)
        #expect(script.recorded == [2, 2])
    }

    @Test func theRetriesAreFewAndThePauseHasACeiling() async throws {
        let script = Script([busy("3600")])
        let response = try await session(script).send("GET", "a.md")
        #expect(response.status == 503)
        #expect(script.count == 1 + WebDAVSession.busyRetries)
        #expect(script.recorded == [WebDAVSession.longestRetryPause, WebDAVSession.longestRetryPause])
        let failure = WebDAVSession.failure(response, "GET", path: "a.md")
        #expect(failure.abortsRun)
    }

    @Test func aServerErrorWithoutRetryAfterOrWithADateIsNotRepeated() async throws {
        for header in [nil, "Wed, 21 Oct 2026 07:28:00 GMT", "-1"] {
            let script = Script([busy(header)])
            let response = try await session(script).send("GET", "a.md")
            #expect(response.status == 503)
            #expect(script.count == 1, "\(header ?? "none")")
            #expect(script.recorded.isEmpty)
        }
    }

    @Test func otherStatusesAreNeverRepeated() async throws {
        let script = Script([WebDAVResponse(status: 500, headers: ["retry-after": "1"])])
        _ = try await session(script).send("GET", "a.md")
        #expect(script.count == 1)
    }
}
