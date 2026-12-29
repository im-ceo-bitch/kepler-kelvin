import CloudKit
import CryptoKit
import Foundation
import Security

// This is the only wire format. Never encode LoginArchive or DeviceLogin into
// the cloud transport. No password, site title, collection or other vault data.
struct KelvinKeyEnvelope: Codable, Sendable {
    private let id: UUID
    private let user: String
    private let rp: String
    private let signingKey: Data
    private let credentialID: Data
    private let handle: Data

    init(_ row: DeviceLogin) throws {
        guard row.isValid, row.backupID == row.id, row.deviceBound == false,
              row.password == nil, let host = row.hosts.first, host == row.title,
              KelvinPasskeyRegistration.validRP(host), let bytes = row.key,
              let credential = row.credentialID, credential.count == 32, let userHandle = row.handle
        else { throw LoginFailure.denied }
        _ = try P256.Signing.PrivateKey(derRepresentation: bytes)
        id = row.id
        user = row.user
        rp = host
        signingKey = bytes
        credentialID = credential
        handle = userHandle
    }

    private static func binding(_ scope: String, _ id: UUID) -> Data {
        Data(("kelvin.key.v1|" + scope + "|" + id.uuidString).utf8)
    }
    func seal(using key: SymmetricKey, scope: String) throws -> Data {
        guard let data = try AES.GCM.seal(JSONEncoder().encode(self), using: key,
                authenticating: Self.binding(scope, id)).combined else { throw LoginFailure.unavailable }
        return data
    }
    static func open(_ data: Data, using key: SymmetricKey, scope: String, id: UUID) throws -> DeviceLogin {
        guard data.count <= 32_768 else { throw LoginFailure.denied }
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: binding(scope, id))
        let value = try JSONDecoder().decode(Self.self, from: bytes)
        guard value.id == id else { throw LoginFailure.denied }
        let row = DeviceLogin(id: id, user: value.user, hosts: [value.rp], title: value.rp,
            key: value.signingKey, credentialID: value.credentialID, handle: value.handle,
            deviceBound: false, backupID: id, backupOwner: scope)
        _ = try Self(row)
        return row
    }
}

enum KelvinPasskeyBackup {
    private static let container = CKContainer(identifier: "iCloud.com.kelvin.ac")
    private static let type = "KelvinPasskeyV1"
    private static func recordID(_ id: UUID) -> CKRecord.ID {
        CKRecord.ID(recordName: "pk1-" + id.uuidString)
    }
    // Partition the synchronizable key references by both accounts. An account
    // switch must never turn a missing remote record into a deletion in another account.
    static func account(_ scope: String) async throws -> String {
        let owner = try await container.userRecordID()
        try Task.checkCancellation()
        return scope + "." + DeviceLogins.scope(owner.recordName)
    }
    private static func query(_ scope: String, id: UUID? = nil) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "kelvin.passkey.backup.v1." + String(scope.prefix(64)),
            kSecAttrSynchronizable as String: true,
            kSecAttrAccessGroup as String: DeviceLogins.group
        ]
        if let id { q[kSecAttrAccount as String] = String(scope.suffix(64)) + "." + id.uuidString }
        return q
    }
    private static func key(_ scope: String, id: UUID) throws -> SymmetricKey {
        var q = query(scope, id: id)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let bytes = result as? Data, bytes.count == 32 else { throw LoginFailure.locked }
        return SymmetricKey(data: bytes)
    }
    private static func removeKey(_ scope: String, id: UUID) throws {
        let status = SecItemDelete(query(scope, id: id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LoginFailure.unavailable }
    }
    private static func fetch(_ id: UUID, owner: String) async throws -> DeviceLogin {
        let saved = try await container.privateCloudDatabase.record(for: recordID(id))
        try Task.checkCancellation()
        guard saved.recordType == type, let encoded = saved["sealed"] as? NSData else { throw LoginFailure.denied }
        let bytes = encoded as Data
        return try await DeviceLogins.offMain {
            try KelvinKeyEnvelope.open(bytes, using: key(owner, id: id), scope: owner, id: id)
        }
    }
    private static func matches(_ original: DeviceLogin, _ copy: DeviceLogin) -> Bool {
        original == copy && original.user.utf8.elementsEqual(copy.user.utf8)
    }
    static func verify(_ row: DeviceLogin, scope: String) async throws -> KelvinPasskeyProof {
        guard row.backupID == row.id, row.password == nil else { throw LoginFailure.denied }
        let owner = try await account(scope)
        guard row.backupOwner == owner, try await matches(row, fetch(row.id, owner: owner)),
              try await account(scope) == owner else { throw LoginFailure.changed }
        return try KelvinPasskeyProof(verified: row)
    }

    #if KELVIN_PROVIDER
    static func save(_ row: DeviceLogin, scope: String, lease: Data) async throws -> KelvinPasskeyProof {
        let value = try KelvinKeyEnvelope(row)
        guard lease.last == 1, try DeviceLogins.owner(lease) == scope, try DeviceLogins.active() == lease
        else { throw LoginFailure.denied }
        let owner = try await account(scope)
        guard row.backupOwner == owner else { throw LoginFailure.denied }
        let sealed = try await DeviceLogins.offMain {
            let secret = SymmetricKey(size: .bits256)
            let bytes = try value.seal(using: secret, scope: owner)
            var add = query(owner, id: row.id)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            add[kSecValueData as String] = secret.withUnsafeBytes { Data($0) }
            try Task.checkCancellation()
            guard try DeviceLogins.active() == lease, SecItemAdd(add as CFDictionary, nil) == errSecSuccess
                else { throw LoginFailure.unavailable }
            return bytes
        }
        do {
            let record = CKRecord(recordType: type, recordID: recordID(row.id))
            record["sealed"] = sealed as NSData
            try Task.checkCancellation()
            guard try DeviceLogins.active() == lease, try await account(scope) == owner else { throw LoginFailure.changed }
            _ = try await container.privateCloudDatabase.save(record)
            let proof = try await verify(row, scope: scope)
            guard try DeviceLogins.active() == lease else { throw LoginFailure.changed }
            return proof
        } catch {
            // The UUID and this wrapping key were minted by this operation.
            // Erase the wrapping key even if an interrupted upload is ambiguous.
            _ = await Task.detached {
                try? removeKey(owner, id: row.id)
                if (try? await account(scope)) == owner,
                   let remote = try? await container.privateCloudDatabase.record(for: recordID(row.id)),
                   remote.recordType == type, remote["sealed"] as? NSData == (sealed as NSData) {
                    _ = try? await container.privateCloudDatabase.deleteRecord(withID: remote.recordID)
                }
            }.value
            throw error
        }
    }
    #endif

    static func delete(_ row: DeviceLogin, scope: String) async throws {
        guard row.backupID == row.id, row.password == nil else { throw LoginFailure.denied }
        let owner = try await account(scope)
        guard row.backupOwner == owner else { throw LoginFailure.denied }
        do {
            let remote = try await fetch(row.id, owner: owner)
            guard matches(row, remote), try await account(scope) == owner else { throw LoginFailure.changed }
            try Task.checkCancellation()
            _ = try await container.privateCloudDatabase.deleteRecord(withID: recordID(row.id))
        } catch let error as CKError where error.code == .unknownItem {
            // A prior delete may have completed before the host committed locally.
            guard try await account(scope) == owner else { throw LoginFailure.changed }
        }
        try removeKey(owner, id: row.id)
    }
    #if !KELVIN_PROVIDER
    static func destroyKeys(scope: String) throws {
        guard scope.utf8.count == 64 else { throw LoginFailure.denied }
        let status = SecItemDelete(query(scope) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LoginFailure.unavailable }
    }

    private static func list(_ owner: String) throws -> [UUID] {
        var q = query(owner)
        q[kSecReturnAttributes as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let records = result as? [[String: Any]] else { throw LoginFailure.unavailable }
        let prefix = String(owner.suffix(64)) + "."
        return records.compactMap {
            guard let item = $0[kSecAttrAccount as String] as? String, item.hasPrefix(prefix) else { return nil }
            return UUID(uuidString: String(item.dropFirst(prefix.count)))
        }
    }
    static func recover(scope: String, archive: LoginArchive) async throws -> (archive: LoginArchive, added: Int, skipped: Int) {
        let owner = try await account(scope)
        let ids = try await DeviceLogins.offMain { try list(owner) }
        var next = archive
        var added = 0
        let existing = Set(archive.entries.map(\.id))
        for id in ids where !existing.contains(id) {
            try Task.checkCancellation()
            let row: DeviceLogin
            do { row = try await fetch(id, owner: owner) }
            catch let error as CKError where error.code == .unknownItem { continue }
            guard !next.entries.contains(where: { $0.hosts == row.hosts && $0.handle == row.handle }),
                  next.insert(row) else { continue }
            added += 1
        }
        guard try await account(scope) == owner else { throw LoginFailure.changed }
        return (next, added, ids.count - added)
    }
    #endif
}
