import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct HTTPRequest: Sendable {
    public var url: URL
    public var method = "POST"
    public var headers: [String: String]
    public var body: Data

    public init(url: URL, method: String = "POST", headers: [String: String], body: Data) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
    }
}

public struct HTTPResponseHead: Sendable {
    public var statusCode: Int
    /// Header names in lower case.
    public var headers: [String: String]

    public init(statusCode: Int, headers: [String: String] = [:]) {
        self.statusCode = statusCode
        self.headers = headers.reduce(into: [:]) { $0[$1.key.lowercased()] = $1.value }
    }
}

/// The part of HTTP the providers need: send a request, get the status line and headers, then the body as a stream
/// of chunks. Cancelling the task that consumes the body (or ends the stream early) cancels the request.
public protocol HTTPTransport: Sendable {
    func send(_ request: HTTPRequest) async throws -> (
        head: HTTPResponseHead, body: AsyncThrowingStream<Data, any Error>
    )
}

/// `URLSession` transport. It works with a delegate instead of `URLSession.bytes`, which does not exist in
/// `FoundationNetworking` on Linux.
public struct URLSessionTransport: HTTPTransport {
    private let configuration: URLSessionConfiguration

    /// - Parameter configuration: the session configuration (tests put a `URLProtocol` in it).
    public init(configuration: URLSessionConfiguration = .ephemeral) {
        self.configuration = configuration
    }

    public func send(_ request: HTTPRequest) async throws -> (
        head: HTTPResponseHead, body: AsyncThrowingStream<Data, any Error>
    ) {
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }

        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        let delegate = StreamingDelegate(body: continuation)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let task = session.dataTask(with: urlRequest)
        continuation.onTermination = { _ in
            task.cancel()
            session.finishTasksAndInvalidate()
        }

        let head: HTTPResponseHead = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (head: CheckedContinuation<HTTPResponseHead, any Error>) in
                delegate.setHeadContinuation(head)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        return (head, stream)
    }
}

final class StreamingDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let body: AsyncThrowingStream<Data, any Error>.Continuation
    private var headContinuation: CheckedContinuation<HTTPResponseHead, any Error>?
    private var headDone = false
    /// A result that arrived before the continuation was registered (cancellation can complete the task first).
    private var earlyHead: Result<HTTPResponseHead, any Error>?

    init(body: AsyncThrowingStream<Data, any Error>.Continuation) {
        self.body = body
    }

    func setHeadContinuation(_ continuation: CheckedContinuation<HTTPResponseHead, any Error>) {
        let early: Result<HTTPResponseHead, any Error>? = lock.withLock {
            if let early = earlyHead {
                earlyHead = nil
                return early
            }
            headContinuation = continuation
            return nil
        }
        if let early { continuation.resume(with: early) }
    }

    private func resumeHead(_ result: Result<HTTPResponseHead, any Error>) {
        let continuation: CheckedContinuation<HTTPResponseHead, any Error>? = lock.withLock {
            guard !headDone else { return nil }
            headDone = true
            defer { headContinuation = nil }
            if headContinuation == nil { earlyHead = result }
            return headContinuation
        }
        continuation?.resume(with: result)
    }

    /// Never follows a redirect: the request carries the API key, and the endpoint of the API does not redirect.
    /// The 3xx answer is delivered as it is (and becomes an error of the provider).
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            resumeHead(.failure(AgentError.malformedResponse("The response is not HTTP.")))
            completionHandler(.cancel)
            return
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String { headers[key] = value }
        }
        resumeHead(.success(HTTPResponseHead(statusCode: http.statusCode, headers: headers)))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        body.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            let mapped: any Error =
                (error as? URLError)?.code == .cancelled
                ? CancellationError() : AgentError.network(Self.describe(error))
            resumeHead(.failure(mapped))
            body.finish(throwing: mapped)
        } else {
            resumeHead(.failure(AgentError.network("The connection closed before a response.")))
            body.finish()
        }
        session.finishTasksAndInvalidate()
    }

    /// The reason of a connection failure, without the URL (it is harmless here, but there is no need for it).
    private static func describe(_ error: any Error) -> String {
        if let urlError = error as? URLError { return "\(urlError.code.rawValue)" }
        return String(describing: type(of: error))
    }
}
