import AuthenticationServices
import CryptoKit
import Foundation
import Security

enum KelvinPasskeyError: Error {
    case excluded, existingAccount, unsupportedAlgorithm
}

// A request-scoped receipt from the provider. Never serialize this or derive BS
// from the existence of a local key. The caller must first establish that this
// specific key has a recoverable copy outside this device.
struct KelvinPasskeyProof: Sendable {
    private let verifiedEntry: DeviceLogin

    init(verified entry: DeviceLogin) throws {
        guard entry.deviceBound != true, entry.key != nil, entry.password == nil,
              let rp = entry.hosts.first, entry.hosts.count == 1,
              KelvinPasskeyRegistration.validRP(rp),
              let credentialID = entry.credentialID, (1...1023).contains(credentialID.count),
              let handle = entry.handle, (1...64).contains(handle.count),
              entry.isValid else { throw LoginFailure.denied }
        verifiedEntry = entry
    }

    fileprivate func authorizes(_ entry: DeviceLogin) -> Bool {
        verifiedEntry == entry && verifiedEntry.user.utf8.elementsEqual(entry.user.utf8) &&
            verifiedEntry.title.utf8.elementsEqual(entry.title.utf8)
    }
}

struct KelvinPasskeyRegistration: Sendable {
    let rp: String
    let user: String
    private let handle: Data
    private let hash: Data
    private let excluded: Set<Data>
    private let pendingID = UUID()

    // AuthenticationServices validates the origin. Keep the exact canonical RP ID
    // for hashing, exclusions and lookup. Never trim it or broaden to a parent site.
    static func validRP(_ rp: String) -> Bool {
        guard DeviceLogin.domain(rp) == rp, let last = rp.split(separator: ".").last else { return false }
        guard !last.allSatisfy(\.isNumber) else { return false }
        return !(last.hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit))
    }

    private init(rp: String, user: String, handle: Data, hash: Data,
                 allowsES256: Bool, excludedIDs: [Data]) throws {
        guard allowsES256 else { throw KelvinPasskeyError.unsupportedAlgorithm }
        guard Self.validRP(rp), (1...64).contains(handle.count), hash.count == 32,
              (1...1024).contains(user.utf8.count), !user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !user.unicodeScalars.contains(where: {
                  $0.properties.isBidiControl || $0.properties.generalCategory == .control ||
                      $0.properties.generalCategory == .lineSeparator || $0.properties.generalCategory == .paragraphSeparator
              }) else { throw LoginFailure.denied }
        self.rp = rp
        self.user = user
        self.handle = handle
        self.hash = hash
        self.excluded = Set(excludedIDs)
    }

    // Check only after the user authorizes the operation. The WebAuthn exclusion
    // error has priority over Kelvin's refusal to replace a working discoverable key.
    func check(in archive: LoginArchive) throws {
        var existingAccount = false
        for entry in archive.entries where entry.hosts == [rp] {
            guard let id = entry.credentialID else { continue }
            if excluded.contains(id) { throw KelvinPasskeyError.excluded }
            if entry.handle == handle { existingAccount = true }
        }
        if existingAccount { throw KelvinPasskeyError.existingAccount }
    }

    private func requireFresh(_ id: Data, in archive: LoginArchive) throws {
        guard id.count == 32, !excluded.contains(id),
              !archive.entries.contains(where: { $0.credentialID == id || $0.id == pendingID })
        else { throw LoginFailure.changed }
    }

    private func requireCandidate(_ entry: DeviceLogin, proof: KelvinPasskeyProof) throws {
        guard proof.authorizes(entry), entry.id == pendingID, entry.deviceBound == false,
              entry.hosts == [rp], entry.handle == handle,
              entry.user.utf8.elementsEqual(user.utf8),
              let id = entry.credentialID, id.count == 32, !excluded.contains(id)
        else { throw LoginFailure.denied }
    }
}

// Fixed WebAuthn layout. Only ES256 and fmt=none are supported. No identifying
// attestation, extensions or signature counter. Only public material enters CBOR.
private enum KelvinPasskeyEncoding {
    static func authenticatorData(rpHash: Data, attested: Bool) throws -> Data {
        guard rpHash.count == 32 else { throw LoginFailure.denied }
        // UP, UV, BE, BS. Both call sites require owner verification and backup proof.
        let flags: UInt8 = 0x01 | 0x04 | 0x08 | 0x10 | (attested ? 0x40 : 0)
        return rpHash + Data([flags, 0, 0, 0, 0])
    }

    static func attestation(rpHash: Data, id: Data, publicKey: Data) throws -> Data {
        guard id.count == 32, publicKey.count == 65, publicKey.first == 4 else { throw LoginFailure.denied }
        var auth = try authenticatorData(rpHash: rpHash, attested: true)
        auth.append(Data(repeating: 0, count: 16)) // Anonymous AAGUID
        auth.append(contentsOf: [0, UInt8(id.count)])
        auth.append(id)
        // Canonical COSE_Key {1: 2 (EC2), 3: -7 (ES256), -1: 1 (P-256), -2: x, -3: y}.
        auth.append(contentsOf: [0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20])
        auth.append(publicKey.dropFirst().prefix(32))
        auth.append(contentsOf: [0x22, 0x58, 0x20])
        auth.append(publicKey.suffix(32))

        guard let length = UInt8(exactly: auth.count) else { throw LoginFailure.unavailable }
        var cbor = Data([0xa3, 0x63])
        cbor.append(contentsOf: "fmt".utf8)
        cbor.append(0x64)
        cbor.append(contentsOf: "none".utf8)
        cbor.append(0x67)
        cbor.append(contentsOf: "attStmt".utf8)
        cbor.append(contentsOf: [0xa0, 0x68])
        cbor.append(contentsOf: "authData".utf8)
        cbor.append(contentsOf: [0x58, length])
        cbor.append(auth)
        return cbor
    }
}

// MARK: - AuthenticationServices

extension KelvinPasskeyRegistration {
    @MainActor
    init(request: ASPasskeyCredentialRequest) throws {
        guard let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity else {
            throw LoginFailure.denied
        }
        // Optional WebAuthn extensions are omitted. Do not create an unusable
        // credential when the RP explicitly requires large-blob storage.
        switch request.extensionInput {
        case .none: break
        case .registration(let input):
            if let blob = input.largeBlob, case .required = blob.supportRequirement { throw LoginFailure.denied }
        case .assertion: throw LoginFailure.denied
        @unknown default: throw LoginFailure.denied
        }
        let algorithms: [ASCOSEAlgorithmIdentifier] = request.supportedAlgorithms
        try self.init(rp: identity.relyingPartyIdentifier, user: identity.userName, handle: identity.userHandle,
                      hash: request.clientDataHash, allowsES256: algorithms.contains(.ES256),
                      excludedIDs: request.excludedCredentials?.map(\.credentialID) ?? [])
    }

    // Staging does not return an ASCredential or imply that the RP accepted it.
    func make(in archive: LoginArchive) throws -> DeviceLogin {
        try check(in: archive)
        var id = Data(count: 32)
        let status = id.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> OSStatus in
            guard let start = bytes.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, bytes.count, start)
        }
        guard status == errSecSuccess else { throw LoginFailure.unavailable }
        try requireFresh(id, in: archive)
        let signer = P256.Signing.PrivateKey(compactRepresentable: false)
        let entry = DeviceLogin(id: pendingID, user: user, hosts: [rp], title: rp, key: signer.derRepresentation,
                                credentialID: id, handle: handle, deviceBound: false)
        guard entry.isValid else { throw LoginFailure.denied }
        return entry
    }

    func finish(_ entry: DeviceLogin, proof: KelvinPasskeyProof) throws -> ASPasskeyRegistrationCredential {
        try requireCandidate(entry, proof: proof)
        guard let key = entry.key, let id = entry.credentialID else { throw LoginFailure.denied }
        let signer = try P256.Signing.PrivateKey(derRepresentation: key)
        let attestation = try KelvinPasskeyEncoding.attestation(rpHash: Data(SHA256.hash(data: Data(rp.utf8))),
                                                               id: id, publicKey: signer.publicKey.x963Representation)
        return ASPasskeyRegistrationCredential(relyingParty: rp, clientDataHash: hash, credentialID: id,
                                               attestationObject: attestation)
    }
}

extension DeviceLogin {
    func assertion(hash: Data, proof: KelvinPasskeyProof) throws -> ASPasskeyAssertionCredential {
        guard hash.count == 32, proof.authorizes(self), let rp = hosts.first,
              let key, let credentialID, let handle else { throw LoginFailure.denied }
        let signer = try P256.Signing.PrivateKey(derRepresentation: key)
        let data = try KelvinPasskeyEncoding.authenticatorData(rpHash: Data(SHA256.hash(data: Data(rp.utf8))),
                                                               attested: false)
        let signature = try signer.signature(for: data + hash)
        return ASPasskeyAssertionCredential(userHandle: handle, relyingParty: rp, signature: signature.derRepresentation,
                                            clientDataHash: hash, authenticatorData: data, credentialID: credentialID)
    }
}
