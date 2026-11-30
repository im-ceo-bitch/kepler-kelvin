import Foundation

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
enum ModelStream {
    static func run(provider: Provider, request: URLRequest, onText: @escaping (String) async -> Void) async throws -> String {
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes,response) = try await session.bytes(for:request)
        guard let http = response as? HTTPURLResponse else { throw DomainError.invalidResponse }
        guard http.statusCode == 200 else { throw DomainError.http(http.statusCode) }
        var finished = false; var count = 0; var payload = [String](); var accumulated = ""; var lastCheckpoint = Date.distantPast
        for try await line in bytes.lines {
            try Task.checkCancellation()
            if line.isEmpty {
                if !payload.isEmpty {
                    let event = try provider.event(payload.joined(separator:"\n")); payload.removeAll()
                    count += event.text.utf8.count; guard count <= 512_000 else { throw DomainError.tooLarge }
                    if !event.text.isEmpty { accumulated += event.text; if Date().timeIntervalSince(lastCheckpoint) >= 0.25 { await onText(accumulated); lastCheckpoint = Date() } }
                    if event.finished { finished = true; break }
                }
            } else if line.hasPrefix("data:") {
                guard line.utf8.count <= 1_000_000 else { throw DomainError.tooLarge }
                payload.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
            }
        }
        await onText(accumulated)
        guard finished, count > 0 else { throw DomainError.truncated }; return accumulated
    }
}
