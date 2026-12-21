import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Bounded, cancellable file I/O. File formats and cryptographic envelopes are unchanged.
enum KelvinBoundedFile {
    static let chunkSize = 256 * 1024
    static func consume(_ source: URL, expected: Int, limit: Int, _ body: (Data) throws -> Void) throws {
        guard source.isFileURL, expected >= 0, expected <= limit else { throw KelvinError.budgetExceeded }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, values.fileSize == expected else { throw KelvinError.invalidInput }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var remaining = expected
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: min(chunkSize, remaining)), !chunk.isEmpty else { throw KelvinError.invalidInput }
            try body(chunk)
            remaining -= chunk.count
        }
        guard (try input.read(upToCount: 1) ?? Data()).isEmpty else { throw KelvinError.invalidInput }
        try Task.checkCancellation()
    }
    static func read(_ source: URL, expected: Int, limit: Int) throws -> Data {
        guard expected >= 0, expected <= limit else { throw KelvinError.budgetExceeded }
        var bytes = Data(); bytes.reserveCapacity(expected)
        try consume(source, expected: expected, limit: limit) { bytes.append($0) }
        return bytes
    }
    /// Writes a private staging file, validates the complete payload, then atomically publishes.
    /// The old destination remains untouched on cancellation, short read or validation failure.
    static func copy(_ source: URL, to destination: URL, expected: Int, limit: Int,
                     consumeChunk: (Data) throws -> Void, validate: () throws -> Void) throws {
        guard destination.isFileURL, expected >= 0, expected <= limit else { throw KelvinError.budgetExceeded }
        try Task.checkCancellation()
        let fm = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".kelvin-stage-" + UUID().uuidString)
        #if os(iOS) || os(tvOS) || os(watchOS)
        let attrs: [FileAttributeKey: Any] = [.protectionKey: FileProtectionType.complete, .posixPermissions: 0o600]
        #else
        let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #endif
        guard fm.createFile(atPath: staging.path, contents: nil, attributes: attrs) else { throw KelvinError.invalidInput }
        defer { try? fm.removeItem(at: staging) }
        let output = try FileHandle(forWritingTo: staging)
        defer { try? output.close() }
        try consume(source, expected: expected, limit: limit) { chunk in
            try consumeChunk(chunk)
            try output.write(contentsOf: chunk)
        }
        try validate()
        try output.synchronize()
        try output.close()
        try Task.checkCancellation()
        // Same-directory POSIX rename is atomic and replaces only after validation.
        let result = staging.path.withCString { src in destination.path.withCString { dst in rename(src, dst) } }
        guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
    }
}

enum KelvinBackground {
    /// Detached work must receive cancellation from its owning UI task explicitly.
    static func run<T: Sendable>(priority: TaskPriority = .userInitiated, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let job = Task.detached(priority: priority) { try Task.checkCancellation(); return try work() }
        return try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
    }
}


#if os(iOS)
/// Never materialize an arbitrarily large remote body before checking its size.
enum KelvinBoundedHTTP {
    static func read(_ session: URLSession, request: URLRequest, limit: Int) async throws -> (Data, URLResponse) {
        guard limit > 0 else { throw KelvinError.budgetExceeded }
        try Task.checkCancellation()
        let (stream, response) = try await session.bytes(for: request)
        defer { stream.task.cancel() }
        guard response.expectedContentLength <= Int64(limit) else { throw KelvinError.budgetExceeded }
        var result = Data()
        if response.expectedContentLength > 0 {
            result.reserveCapacity(min(Int(response.expectedContentLength), 256 * 1024))
        }
        for try await byte in stream {
            guard result.count < limit else { throw KelvinError.budgetExceeded }
            if result.count % 16_384 == 0 { try Task.checkCancellation() }
            result.append(byte)
        }
        try Task.checkCancellation()
        return (result, response)
    }
}
#endif
