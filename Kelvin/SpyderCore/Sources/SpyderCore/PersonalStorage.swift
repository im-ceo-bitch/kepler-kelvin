import Foundation
import CryptoKit

public enum PersonalStorageError: LocalizedError {
    case invalid, unavailable, conflict, tooLarge, notFound, rollback, checkpointUnavailable
    public var errorDescription: String? {
        switch self {
        case .invalid: return "Invalid identity, storage data or configuration."
        case .unavailable: return "Storage replicas unavailable or inconsistent. No successful backup confirmed."
        case .conflict: return "Conflicting versions. No automatic overwrite."
        case .tooLarge: return "Snapshot exceeds the 8 MB test limit."
        case .notFound: return "No snapshot found on the configured replicas."
        case .rollback: return "Replica snapshot is older than or conflicts with the last locally confirmed version."
        case .checkpointUnavailable: return "Local recovery checkpoint unavailable. No backup or restore confirmed."
        }
    }
}
public enum PersonalStorageDomain: String, CaseIterable { case vault, memory }

/// Root-only test protocol. Do not use the Block 01 delegated recovery keys.
/// Each snapshot has a fresh content key; it is wrapped with a separate root-derived key.
public struct PersonalStorageRoot {
    private let signer: Curve25519.Signing.PrivateKey
    private let wrapping: SymmetricKey
    public let locator: String
    public init(phrase: String, expectedIdentity: String, domain: PersonalStorageDomain) throws {
        let canonical = try PersonalIdentity.canonicalPhrase(phrase)
        guard try PersonalIdentity.identityID(canonical) == expectedIdentity else { throw PersonalStorageError.invalid }
        signer = try Curve25519.Signing.PrivateKey(rawRepresentation: PersonalIdentity.derive(canonical, purpose: "storage-signing.v2." + domain.rawValue).withUnsafeBytes { Data($0) })
        wrapping = PersonalIdentity.derive(canonical, purpose: "storage-wrap.v2." + domain.rawValue)
        locator = signer.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined()
    }
    public static let maximumPlaintext = 8_000_000
    public static let maximumWire = maximumPlaintext + 228
    public struct Head {
        public let wire: Data, sequence: UInt64, digest: Data, previous: Data
    }
    public func verify(_ wire: Data) throws -> Head {
        guard wire.count >= 228, wire.count <= Self.maximumWire, wire.prefix(4) == Data("SPP2".utf8),
              wire.subdata(in: 4..<36) == signer.publicKey.rawRepresentation else { throw PersonalStorageError.invalid }
        let seq = wire[36..<44].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        let prev = wire.subdata(in: 44..<76)
        guard seq > 0, (seq == 1) == (prev == Data(repeating: 0, count: 32)), signer.publicKey.isValidSignature(Data(wire.suffix(64)), for: Data(wire.dropLast(64))) else { throw PersonalStorageError.invalid }
        return Head(wire: wire, sequence: seq, digest: Data(SHA256.hash(data: wire)), previous: prev)
    }
    public func seal(_ plaintext: Data, after previous: Head?) throws -> Head {
        guard plaintext.count <= Self.maximumPlaintext else { throw PersonalStorageError.tooLarge }
        let prior = try previous.map { try verify($0.wire) }
        let n = prior?.sequence ?? 0
        guard n < UInt64.max else { throw PersonalStorageError.invalid }
        var seq = (n + 1).bigEndian
        let header = Data("SPP2".utf8) + signer.publicKey.rawRepresentation + withUnsafeBytes(of: &seq) { Data($0) } + (prior?.digest ?? Data(repeating: 0, count: 32))
        let contentKey = SymmetricKey(size: .bits256)
        guard let wrapped = try AES.GCM.seal(contentKey.withUnsafeBytes { Data($0) }, using: wrapping, authenticating: header).combined,
              let sealed = try AES.GCM.seal(plaintext, using: contentKey, authenticating: header + wrapped).combined else { throw PersonalStorageError.invalid }
        let body = header + wrapped + sealed
        return try verify(body + signer.signature(for: body))
    }
    public func open(_ head: Head) throws -> Data {
        let checked = try verify(head.wire), wire = checked.wire
        let header = wire.prefix(76), wrapped = wire.subdata(in: 76..<136)
        let key = try AES.GCM.open(AES.GCM.SealedBox(combined: wrapped), using: wrapping, authenticating: header)
        guard key.count == 32 else { throw PersonalStorageError.invalid }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: wire.subdata(in: 136..<(wire.count-64))), using: SymmetricKey(data: key), authenticating: header + wrapped)
    }
}

/// Fixed operator-configured replicas, no central account. Test-only; no consensus/finality.
/// All replicas must agree before a fresh publication; recovery accepts a matching majority
/// but refuses divergent observed heads. No claim of Byzantine freshness.
public final class PersonalStorageClient: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let origins: [URL]
    private lazy var session: URLSession = { let config = URLSessionConfiguration.ephemeral; config.timeoutIntervalForRequest = 15; config.timeoutIntervalForResource = 45; config.urlCache = nil; config.httpCookieStorage = nil; config.httpShouldSetCookies = false; config.urlCredentialStorage = nil; return URLSession(configuration: config, delegate: self, delegateQueue: nil) }()
    public init(origins: [String]) throws {
        let urls = try origins.map { raw -> URL in
            guard let parts = URLComponents(string: raw), parts.scheme == "https", let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, parts.path.isEmpty || parts.path == "/", let url = parts.url else { throw PersonalStorageError.invalid }; return url
        }
        guard urls.count == 3, Set(urls.compactMap { $0.host?.lowercased() }).count == 3 else { throw PersonalStorageError.invalid }
        self.origins = urls; super.init()
    }
    public func close() { session.invalidateAndCancel() }
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    private func url(_ origin: URL, _ root: PersonalStorageRoot) -> URL { origin.appendingPathComponent("v1").appendingPathComponent(root.locator).appendingPathComponent("head") }
    private func read(_ origin: URL, _ root: PersonalStorageRoot) async throws -> PersonalStorageRoot.Head? {
        let (bytes, response) = try await session.bytes(from: url(origin, root))
        guard let http = response as? HTTPURLResponse else { throw PersonalStorageError.unavailable }
        if http.statusCode == 404 { return nil }
        guard http.statusCode == 200 else { throw PersonalStorageError.unavailable }
        var data = Data(); for try await byte in bytes { guard data.count < PersonalStorageRoot.maximumWire else { throw PersonalStorageError.tooLarge }; data.append(byte) }
        return try root.verify(data)
    }
    private func observed(_ root: PersonalStorageRoot) async throws -> (heads: [PersonalStorageRoot.Head?], failures: Int) {
        var heads: [PersonalStorageRoot.Head?] = []; var failures = 0
        for origin in origins {
            do { heads.append(try await read(origin, root)) }
            catch let error as PersonalStorageError { if case .unavailable = error { failures += 1 } else { throw error } }
            catch { try Task.checkCancellation(); failures += 1 }
        }
        return (heads, failures)
    }
    private func validateCheckpoint(_ head: PersonalStorageRoot.Head?, root: PersonalStorageRoot) throws {
        try PersonalStorageCheckpointStore.validate(locator: root.locator, head: head)
    }
    private func confirm(_ head: PersonalStorageRoot.Head, root: PersonalStorageRoot) throws {
        try PersonalStorageCheckpointStore.confirm(locator: root.locator, head: head)
    }
    public func restore(root: PersonalStorageRoot) async throws -> Data {
        let observation = try await observed(root)
        let present = observation.heads.compactMap { $0 }
        if present.isEmpty && observation.failures == 0 { try validateCheckpoint(nil, root: root); throw PersonalStorageError.notFound }
        guard let head = present.first, present.count >= 2, present.allSatisfy({ $0.digest == head.digest }) else { throw PersonalStorageError.conflict }
        try validateCheckpoint(head, root: root)
        let plaintext = try root.open(head); try confirm(head, root: root); return plaintext
    }
    private func put(_ head: PersonalStorageRoot.Head, root: PersonalStorageRoot, origin: URL) async throws {
        var request = URLRequest(url: url(origin, root)); request.httpMethod = "PUT"; request.httpBody = head.wire; request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 204 else { throw PersonalStorageError.conflict }
        for try await _ in bytes { throw PersonalStorageError.invalid }
        guard let confirmed = try await read(origin, root), confirmed.digest == head.digest else { throw PersonalStorageError.unavailable }
    }
    /// Explicit repair for a partially published version. Refuses same-sequence forks.
    public func repair(root: PersonalStorageRoot) async throws {
        let o = try await observed(root); guard o.failures == 0 else { throw PersonalStorageError.unavailable }
        let heads = o.heads.compactMap { $0 }; guard let latest = heads.max(by: { $0.sequence < $1.sequence }) else { throw PersonalStorageError.notFound }
        guard heads.allSatisfy({ $0.digest == latest.digest || ($0.sequence < latest.sequence && $0.sequence + 1 == latest.sequence && $0.digest == latest.previous) }), o.heads.allSatisfy({ $0 != nil || latest.sequence == 1 }) else { throw PersonalStorageError.conflict }
        try validateCheckpoint(latest, root: root)
        _ = try root.open(latest)
        for origin in origins { try Task.checkCancellation(); try await put(latest, root: root, origin: origin) }
        try confirm(latest, root: root)
    }
    public func publish(_ plaintext: Data, root: PersonalStorageRoot, expectedDigest: Data?) async throws {
        let o = try await observed(root); guard o.failures == 0, o.heads.count == 3 else { throw PersonalStorageError.unavailable }
        let heads = o.heads.compactMap { $0 }; let previous = heads.first
        guard heads.isEmpty || (heads.count == 3 && heads.allSatisfy({ $0.digest == previous?.digest })) else { throw PersonalStorageError.conflict }
        try validateCheckpoint(previous, root: root)
        guard previous?.digest == expectedDigest else { throw PersonalStorageError.conflict }
        if let previous { _ = try root.open(previous); try confirm(previous, root: root) }
        let head = try root.seal(plaintext, after: previous)
        for origin in origins { try Task.checkCancellation(); try await put(head, root: root, origin: origin) }
        try confirm(head, root: root)
    }
    public func readForEdit(root: PersonalStorageRoot) async throws -> (Data?, Data?) {
        let o = try await observed(root); guard o.failures == 0 else { throw PersonalStorageError.unavailable }
        let heads = o.heads.compactMap { $0 }; if heads.isEmpty { try validateCheckpoint(nil, root: root); return (nil,nil) }
        guard let head = heads.first, heads.count == 3, heads.allSatisfy({ $0.digest == head.digest }) else { throw PersonalStorageError.conflict }
        try validateCheckpoint(head, root: root)
        let plaintext = try root.open(head); try confirm(head, root: root); return (plaintext, head.digest)
    }
}
