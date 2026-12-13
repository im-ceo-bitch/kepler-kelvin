import Foundation

public enum KelvinPassFile {
    /// Bounded read of a regular local file. The caller manages security-scoped URLs
    /// and file coordination for external/cloud providers in Stage 09.
    /// The result is still UNAUTHENTICATED. No secrets are decrypted by this API.
    public static func readEnvelope(from url: URL) throws -> KelvinPassEnvelope {
        guard url.isFileURL else { throw KelvinPassError.invalidValue }
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard properties.isRegularFile == true else { throw KelvinPassError.invalidValue }
        guard let size = properties.fileSize, size >= 0, size <= KelvinPassLimits.maxEnvelopeBytes else { throw KelvinPassError.limitExceeded }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while true {
            // Also bound bytes actually read; file metadata may be stale.
            let request = min(64 * 1024, KelvinPassLimits.maxEnvelopeBytes - data.count + 1)
            guard let chunk = try handle.read(upToCount: request), !chunk.isEmpty else { break }
            guard chunk.count <= KelvinPassLimits.maxEnvelopeBytes - data.count else { throw KelvinPassError.limitExceeded }
            data.append(chunk)
        }
        return try KelvinPassEnvelope.decode(data)
    }
}
