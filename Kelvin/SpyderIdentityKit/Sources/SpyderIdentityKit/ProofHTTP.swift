import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Read-only, untrusted proof sources. Only the native Light Node verifies trust.
/// URL origins are selected by the host, never returned by a directory or peer.
public struct SpyderIdentityProofSource: Sendable {
    public enum Failure: Error { case invalidOrigin, response, tooLarge, invalidProof, stale, budget, allSourcesFailed, busy }
    public typealias Fetch = @Sendable (URL, Int) async throws -> Data
    let origin: URL
    let fetch: Fetch
    public init(origin: URL, fetch: @escaping Fetch = { url, limit in try await SpyderBoundedProofHTTP.fetch(url, limit) }) throws {
        guard let c = URLComponents(url: origin, resolvingAgainstBaseURL: false),
              c.scheme == "https", let host = c.host, !host.isEmpty,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              c.path.isEmpty || c.path == "/" else { throw Failure.invalidOrigin }
        self.origin = origin; self.fetch = fetch
    }
    struct Snapshot: Decodable { let height: UInt64; let snapshot: String; let proof_required: Bool }
    func snapshot() async throws -> Snapshot {
        let data = try await fetch(origin.appendingPathComponent("v1/identity/snapshot"), 36 * 1024 * 1024)
        guard data.count <= 36 * 1024 * 1024 else { throw Failure.tooLarge }
        let s = try JSONDecoder().decode(Snapshot.self, from: data)
        guard s.height > 0, s.proof_required, !s.snapshot.isEmpty, s.snapshot.utf8.count <= 16 * 1024 * 1024 else { throw Failure.invalidProof }
        return s
    }
    func evidence(_ height: UInt64) async throws -> String {
        let data = try await fetch(origin.appendingPathComponent("v1/identity/evidence/\(height)"), 4 * 1024 * 1024)
        guard !data.isEmpty, data.count <= 4 * 1024 * 1024, let s = String(data: data, encoding: .utf8) else { throw Failure.invalidProof }
        return s
    }
}

/// Bounded HTTPS GET, no cookies, redirects, authorization, or shared cache.
/// Each request has its own serialized delegate, and is cancelled on overflow.
public enum SpyderBoundedProofHTTP {
    public static func fetch(_ url: URL, _ limit: Int) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "GET"; request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await execute(request, limit: limit, expectedStatus: 200)
    }
    static func submit(_ url: URL, body: Data) async throws -> Data {
        guard url.scheme == "https", !body.isEmpty, body.count <= 4096 else { throw SpyderIdentityProofSource.Failure.response }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"; request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await execute(request, limit: 4096, expectedStatus: 202)
    }
    private static func execute(_ request: URLRequest, limit: Int, expectedStatus: Int) async throws -> Data {
        guard limit > 0, limit <= 36 * 1024 * 1024 else { throw SpyderIdentityProofSource.Failure.tooLarge }
        let delegate = Collector(limit: limit, expectedStatus: expectedStatus)
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in delegate.start(request, continuation) }
        }, onCancel: { delegate.cancel() })
    }
    private final class Collector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let limit: Int
        let expectedStatus: Int
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Data, Error>?
        private var session: URLSession?
        private var buffer = Data()
        private var cancelled = false
        init(limit: Int, expectedStatus: Int) { self.limit = limit; self.expectedStatus = expectedStatus }
        func start(_ request: URLRequest, _ c: CheckedContinuation<Data, Error>) {
            lock.lock(); defer { lock.unlock() }
            if cancelled { c.resume(throwing: CancellationError()); return }
            continuation = c
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCache = nil
            config.urlCredentialStorage = nil; config.timeoutIntervalForRequest = 15; config.timeoutIntervalForResource = 45
            let q = OperationQueue(); q.maxConcurrentOperationCount = 1
            let s = URLSession(configuration: config, delegate: self, delegateQueue: q)
            session = s
            s.dataTask(with: request).resume()
        }
        func cancel() { lock.lock(); cancelled = true; lock.unlock(); finish(.failure(CancellationError())) }
        private func finish(_ result: Result<Data, Error>) {
            lock.lock(); let c = continuation; continuation = nil; let s = session; session = nil; buffer = Data(); lock.unlock()
            s?.invalidateAndCancel(); c?.resume(with: result)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse, http.statusCode == expectedStatus,
                  response.expectedContentLength <= Int64(limit) else { completionHandler(.cancel); finish(.failure(SpyderIdentityProofSource.Failure.response)); return }
            completionHandler(.allow)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock(); guard continuation != nil else { lock.unlock(); return }
            guard data.count <= limit - buffer.count else { lock.unlock(); finish(.failure(SpyderIdentityProofSource.Failure.tooLarge)); return }
            buffer.append(data); lock.unlock()
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { finish(.failure(error)); return }
            lock.lock(); let data = buffer; lock.unlock(); finish(.success(data))
        }
    }
}

