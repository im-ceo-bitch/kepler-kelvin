import Foundation

public enum IdentityError: Error, Equatable { case invalid, wrongNetwork, wrongAccount, expired, unverified, blocked, unavailable, alreadyEnrolled, keychain(Int32) }
public enum IdentityRole: String, Codable, Sendable { case wallet, kelvin, os
    var code: UInt8 { switch self { case .wallet: return 1; case .kelvin: return 2; case .os: return 3 } }
}
public enum IdentityWire {
    public static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    public static func bytes(_ text: String, count: Int = 32) throws -> Data {
        let a = Array(text.utf8)
        guard (1...64).contains(count), a.count == count * 2, a.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw IdentityError.invalid }
        func n(_ c: UInt8) -> UInt8 { c <= 57 ? c - 48 : c - 87 }
        return Data(stride(from: 0, to: a.count, by: 2).map { n(a[$0]) * 16 + n(a[$0+1]) })
    }
    static func field(_ data: Data) -> Data { withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) } + data }
    static func number(_ n: UInt64) -> Data { withUnsafeBytes(of: n.bigEndian) { Data($0) } }
    public static func label(_ input: String) throws -> String {
        guard input.utf8.count <= 64, input.utf8.allSatisfy({ $0 < 128 }) else { throw IdentityError.invalid }
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasSuffix(".spyder") { s.removeLast(7) }
        let reserved = ["admin","api","root","wallet","support","spyder","spider","system","security","official","messenger","vault","network","status","www","dns","postmaster"]
        guard (3...32).contains(s.utf8.count), s.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }), !s.hasPrefix("-"), !s.hasSuffix("-"), !s.hasPrefix("xn--"), !reserved.contains(s) else { throw IdentityError.invalid }
        return s
    }
}
public struct IdentityNetwork: Codable, Equatable, Sendable {
    public let chain_id: String, genesis_hash: String, validator_set_hash: String
    enum CodingKeys: String, CodingKey { case chain_id, genesis_hash, validator_set_hash }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(chainID: c.decode(String.self, forKey: .chain_id), genesis: c.decode(String.self, forKey: .genesis_hash), validatorSetHash: c.decode(String.self, forKey: .validator_set_hash))
    }
    public init(chainID: String, genesis: String, validatorSetHash: String) throws {
        guard ["spider-identity-devnet-1", "spider-names-devnet-1"].contains(chainID) else { throw IdentityError.wrongNetwork }
        _ = try IdentityWire.bytes(genesis); _ = try IdentityWire.bytes(validatorSetHash)
        chain_id = chainID; genesis_hash = genesis; validator_set_hash = validatorSetHash
    }
}
public struct IdentityChallenge: Codable, Equatable, Sendable {
    public let chain_id: String, genesis_hash: String, identity_id: String, device_key: String
    public let role: IdentityRole
    public let audience: String, nonce: String
    public let issued_at: UInt64, expires_at: UInt64, minimum_height: UInt64
    public init(network: IdentityNetwork, identity: String, device: String, role: IdentityRole, audience: String, nonce: String, issuedAt: UInt64, expiresAt: UInt64, minimumHeight: UInt64) {
        chain_id = network.chain_id; genesis_hash = network.genesis_hash; identity_id = identity; device_key = device; self.role = role; self.audience = audience; self.nonce = nonce; issued_at = issuedAt; expires_at = expiresAt; minimum_height = minimumHeight
    }
    public func signingBytes(network: IdentityNetwork, identity: String, device: String, role expectedRole: IdentityRole, audience expectedAudience: String, now: UInt64, verifiedHeight: UInt64) throws -> Data {
        guard chain_id == network.chain_id, genesis_hash == network.genesis_hash else { throw IdentityError.wrongNetwork }
        guard identity_id == identity, device_key == device, role == expectedRole, audience == expectedAudience, identity != device else { throw IdentityError.wrongAccount }
        guard expires_at > issued_at, expires_at - issued_at <= 120, now >= issued_at, now < expires_at else { throw IdentityError.expired }
        guard verifiedHeight >= minimum_height, verifiedHeight > 0 else { throw IdentityError.unverified }
        guard (1...128).contains(audience.utf8.count), audience.utf8.allSatisfy({ (33...126).contains($0) }) else { throw IdentityError.invalid }
        let n = try IdentityWire.bytes(nonce); guard n.contains(where: { $0 != 0 }) else { throw IdentityError.invalid }
        var out = Data("SPIDER/IDENTITY/SESSION/V1\0".utf8)
        out += IdentityWire.field(Data(chain_id.utf8)); out += try IdentityWire.bytes(genesis_hash); out += try IdentityWire.bytes(identity_id); out += try IdentityWire.bytes(device_key); out.append(role.code)
        out += IdentityWire.field(Data(audience.utf8)); out += n
        for x in [issued_at, expires_at, minimum_height] { out += IdentityWire.number(x) }
        return out
    }
}
public struct IdentitySessionProof: Codable, Sendable { public let challenge: IdentityChallenge; public let signature: String }
public struct IdentityOperation: Codable, Equatable, Sendable {
    public struct Operation: Codable, Equatable, Sendable { public let kind: String; public let controller_key: String?; public let device_key: String?; public let role: IdentityRole?; public let name: String? }
    public let version: UInt8, chain_id: String, genesis_hash: String, identity_id: String
    public let sequence: UInt64, valid_from: UInt64, valid_until: UInt64
    public let author_key: String, operation: Operation
    // Root-authorized setup only, not general transaction signing. Template must originate in local Light Node.
    public func setupBytes(network: IdentityNetwork, identity: String, device: String, controller: String, role: IdentityRole, requestedName: String?, height: UInt64) throws -> Data {
        guard chain_id == network.chain_id, genesis_hash == network.genesis_hash else { throw IdentityError.wrongNetwork }
        guard version == 1, identity_id == identity, author_key == identity, identity != device, controller != identity, controller != device,
              height < UInt64.max - 33, valid_from == height + 1, valid_until == valid_from + 32, sequence < UInt64.max else { throw IdentityError.invalid }
        _ = try IdentityWire.bytes(controller); _ = try IdentityWire.bytes(device)
        var out = Data("SPIDER/IDENTITY/OP/V1\0".utf8); out.append(version); out += IdentityWire.field(Data(chain_id.utf8)); out += try IdentityWire.bytes(genesis_hash); out += try IdentityWire.bytes(identity_id)
        for n in [sequence, valid_from, valid_until] { out += IdentityWire.number(n) }; out += try IdentityWire.bytes(author_key)
        switch operation.kind {
        case "identity_register":
            guard sequence == 0, operation.controller_key == controller, operation.device_key == nil, operation.role == nil, operation.name == nil else { throw IdentityError.invalid }
            out.append(1); out += try IdentityWire.bytes(controller)
        case "device_enroll":
            guard sequence > 0, operation.controller_key == nil, operation.device_key == device, operation.role == role, operation.name == nil else { throw IdentityError.invalid }
            out.append(2); out += try IdentityWire.bytes(device); out.append(role.code)
        case "name_claim":
            guard chain_id == "spider-names-devnet-1", sequence > 0, let name = operation.name, name == requestedName, try IdentityWire.label(name) == name, operation.controller_key == nil, operation.device_key == nil, operation.role == nil else { throw IdentityError.invalid }
            out.append(6); out += IdentityWire.field(Data(name.utf8))
        default: throw IdentityError.invalid
        }
        return out
    }
    public static func proofBytes(_ bytes: Data) -> Data { Data("SPIDER/IDENTITY/KEY-PROOF/V1\0".utf8) + IdentityWire.field(bytes) }
}
public struct SignedIdentityOperation: Codable, Sendable { public let payload: IdentityOperation; public let signature: String; public let key_proof: String? }
