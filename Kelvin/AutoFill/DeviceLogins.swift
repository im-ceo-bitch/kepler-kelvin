import AuthenticationServices
import CryptoKit
import LocalAuthentication
import Security
import Foundation
import Darwin
import Synchronization

enum LoginFailure: Error { case denied, changed, unavailable, cancelled, notFound, locked }

struct DeviceLogin: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    let user: String
    let hosts: [String]
    let title: String
    var password: String?
    var key: Data?
    var credentialID: Data?
    var handle: Data?
    // nil on records imported by the v1 exchange. Never infer a cloud backup
    // from the presence of a private key.
    var deviceBound: Bool? = nil
    var backupID: UUID? = nil
    var backupOwner: String? = nil

    static func host(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.encodedHost else { return nil }
        return domain(name)
    }

    static func domain(_ raw: String) -> String? {
        guard (1...253).contains(raw.utf8.count), raw.utf8.allSatisfy({
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46
        }) else { return nil }
        let labels = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ (1...63).contains($0.utf8.count) && $0.first != "-" && $0.last != "-" }) else { return nil }
        return raw.lowercased()
    }

    var isValid: Bool {
        guard user.utf8.count <= 4096, title.utf8.count <= 1024, hosts.count <= 128,
              !user.unicodeScalars.contains(where: { $0.properties.isBidiControl ||
                  $0.properties.generalCategory == .control || $0.properties.generalCategory == .lineSeparator ||
                  $0.properties.generalCategory == .paragraphSeparator }),
              Set(hosts).count == hosts.count, hosts.allSatisfy({ Self.domain($0) == $0 }) else { return false }
        if let password {
            return (1...8192).contains(password.utf8.count) && key == nil && handle == nil &&
                credentialID == nil && deviceBound == nil && backupID == nil && backupOwner == nil
        }
        guard let key, !key.isEmpty, key.count <= 4096, let credentialID, (1...1023).contains(credentialID.count),
              let handle, (1...64).contains(handle.count), hosts.count == 1 else { return false }
        if backupID == nil { return backupOwner == nil }
        return backupID == id && deviceBound == false && backupOwner?.utf8.count == 129
    }

    static func service(_ service: ASCredentialServiceIdentifier) -> String? {
        switch service.type {
        case .domain: return domain(service.identifier)
        case .URL: return URL(string: service.identifier).flatMap(host)
        default: return nil
        }
    }

    var identities: [any ASCredentialIdentity] {
        // Historical device-only keys cannot satisfy a backed-up assertion.
        // They remain visible for management, but cannot be keyboard choices.
        guard isValid, deviceBound != true else { return [] }
        if let credentialID, let handle, let rp = hosts.first {
            return [ASPasskeyCredentialIdentity(relyingPartyIdentifier: rp, userName: user,
                credentialID: credentialID, userHandle: handle, recordIdentifier: id.uuidString)]
        }
        return hosts.map { host in
            ASPasswordCredentialIdentity(serviceIdentifier: .init(identifier: host, type: .domain),
                user: user, recordIdentifier: id.uuidString)
        }
    }
    func matches(_ identity: ASPasswordCredentialIdentity) -> Bool {
        guard let host = Self.service(identity.serviceIdentifier) else { return false }
        return password != nil && hosts.contains(host) && identity.user.utf8.elementsEqual(user.utf8)
            && identity.recordIdentifier == id.uuidString
    }
    func matches(_ identity: ASPasskeyCredentialIdentity) -> Bool {
        deviceBound != true && credentialID == identity.credentialID && handle == identity.userHandle &&
        user.utf8.elementsEqual(identity.userName.utf8) && hosts == [identity.relyingPartyIdentifier] &&
        identity.recordIdentifier == id.uuidString
    }
}

struct LoginArchive: Codable, Sendable {
    var revision = UUID()
    var entries = [DeviceLogin]()
    // In-memory generation only. It cannot be copied in by an exported credential.
    var sourceToken: Data?
    // Unsubmitted generated values never enter the visible list or the system index.
    private var pending: [Draft]? = nil
    // Transient only. An unchanged service password can still consume a staged
    // value, or expire old drafts that must be removed in the same transaction.
    fileprivate(set) var needsDraftCleanup = false
    init(revision: UUID = UUID(), entries: [DeviceLogin] = [], sourceToken: Data? = nil) {
        self.revision = revision
        self.entries = entries
        self.sourceToken = sourceToken
    }
    private enum CodingKeys: String, CodingKey { case revision, entries, pending }
    private struct Draft: Codable, Sendable {
        let ticket: Data
        let host: String
        let value: String
        let expires: Date
    }
    mutating func expireDrafts(now: Date = Date()) {
        let before = pending?.count
        pending?.removeAll { $0.expires <= now || $0.expires > now.addingTimeInterval(900) }
        if before != pending?.count { needsDraftCleanup = true }
        if pending?.isEmpty == true { pending = nil }
    }
    mutating func stage(_ row: DeviceLogin, ticket: Data, now: Date = Date()) throws {
        guard ticket.count == 32, row.isValid, row.hosts.count == 1, let secret = row.password
            else { throw LoginFailure.denied }
        expireDrafts(now: now)
        var values = pending ?? []
        values.removeAll { $0.ticket == ticket && $0.host == row.hosts[0] }
        values.append(Draft(ticket: ticket, host: row.hosts[0], value: secret, expires: now.addingTimeInterval(900)))
        pending = Array(values.suffix(8))
    }
    // Never substitute pending bytes for a final value returned by the OS.
    mutating func finishDraft(_ row: DeviceLogin, ticket: Data, now: Date = Date()) -> Bool {
        expireDrafts(now: now)
        guard row.hosts.count == 1, let value = row.password,
              let match = pending?.first(where: { $0.ticket == ticket && $0.host == row.hosts[0] }) else { return false }
        pending?.removeAll { $0.ticket == ticket && $0.host == row.hosts[0] }
        needsDraftCleanup = true
        return value.utf8.elementsEqual(match.value.utf8)
    }
    mutating func insert(_ next: DeviceLogin) -> Bool {
        guard next.isValid else { return false }
        if entries.contains(where: { old in
            if old.id == next.id { return true }
            if let id = next.credentialID { return old.credentialID == id && old.hosts == next.hosts }
            return old.password?.utf8.elementsEqual((next.password ?? "").utf8) == true &&
                old.user.utf8.elementsEqual(next.user.utf8) && old.hosts == next.hosts &&
                (!next.hosts.isEmpty || old.title == next.title)
        }) { return false }
        entries.append(next)
        return true
    }

    func validate(previous: LoginArchive? = nil) throws {
        var ids = Set<UUID>()
        // Preserve legacy rows which cannot be suggested. They can be repaired
        // or deleted individually without making the rest of the vault unusable.
        for row in entries {
            guard ids.insert(row.id).inserted else { throw LoginFailure.changed }
            guard row.isValid || previous?.entries.contains(row) == true else { throw LoginFailure.denied }
        }
    }
}

// A save event describes ONE service. Never overwrite the password of another
// host in an imported multi-site item or infer a login by suffix.
enum PasswordChange: Equatable {
    case insert, unchanged(UUID), update(UUID), ambiguous

    static func plan(_ incoming: DeviceLogin, in archive: LoginArchive) throws -> Self {
        guard incoming.isValid, incoming.hosts.count == 1, let password = incoming.password else { throw LoginFailure.denied }
        let matches = archive.entries.filter {
            $0.password != nil && $0.hosts.contains(incoming.hosts[0]) && $0.user.utf8.elementsEqual(incoming.user.utf8)
        }
        guard !matches.isEmpty else { return .insert }
        guard matches.count == 1, let old = matches.first else { return .ambiguous }
        if old.password?.utf8.elementsEqual(password.utf8) == true { return .unchanged(old.id) }
        guard !incoming.user.isEmpty else { return .ambiguous }
        return .update(old.id)
    }

    func apply(_ incoming: DeviceLogin, to archive: inout LoginArchive) throws {
        guard try Self.plan(incoming, in: archive) == self else { throw LoginFailure.changed }
        switch self {
        case .unchanged: return
        case .ambiguous: throw LoginFailure.changed
        case .insert:
            guard archive.insert(incoming) else { throw LoginFailure.changed }
        case .update(let id):
            guard let i = archive.entries.firstIndex(where: { $0.id == id }) else { throw LoginFailure.changed }
            let old = archive.entries[i]
            let other = old.hosts.filter { $0 != incoming.hosts[0] }
            if other.isEmpty {
                archive.entries[i].password = incoming.password
            } else {
                guard archive.insert(incoming) else { throw LoginFailure.changed }
                archive.entries[i] = DeviceLogin(id: old.id, user: old.user, hosts: other, title: old.title, password: old.password)
            }
        }
    }
}

// Interprocess exclusion only around validation and atomic installation.
// Do not suspend or call LocalAuthentication or network services while holding this lock.
final class LoginFileLock {
    private let fd: Int32
    init(at url: URL, nonblocking: Bool = false) throws {
        let file = open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw LoginFailure.unavailable }
        let mode = nonblocking ? LOCK_EX | LOCK_NB : LOCK_EX
        while flock(file, mode) != 0 {
            if errno == EINTR { continue }
            let retry = errno == EWOULDBLOCK
            close(file)
            throw retry ? LoginFailure.changed : LoginFailure.unavailable
        }
        fd = file
    }
    deinit { _ = flock(fd, LOCK_UN); close(fd) }
}

enum LoginDisk {
    static func critical<T>(at root: URL, _ body: () throws -> T) throws -> T {
        let lock = try LoginFileLock(at: root.appendingPathComponent("writer.lock"))
        return try withExtendedLifetime(lock, body)
    }

    static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    static func install(_ bytes: Data, at url: URL, expected old: Data?,
                        authorize: () throws -> Void, prepare: (URL) throws -> Void) throws {
        let root = url.deletingLastPathComponent()
        let staged = root.appendingPathComponent(".saving-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staged) }
        try bytes.write(to: staged, options: [.withoutOverwriting, .completeFileProtection])
        try prepare(staged)
        try critical(at: root) {
            guard try read(url) == old else { throw LoginFailure.changed }
            try authorize()
            try Task.checkCancellation()
            guard rename(staged.path, url.path) == 0 else { throw LoginFailure.unavailable }
        }
    }
}

// A short, in-process receipt for an acknowledged system replacement. There
// are no logins here. The grant rotates on sign-out or a permissions change.
// A failed replacement, a manual retry or a new process never trusts it.
struct LoginIndexReceipt: Sendable {
    private let grant: Data
    private let revision: UUID
    private let token: Data
    private let refreshed: ContinuousClock.Instant

    init?(_ archive: LoginArchive, grant: Data, now: ContinuousClock.Instant = .now) {
        guard let token = archive.sourceToken, token.count == 32, grant.count == 101 else { return nil }
        self.grant = grant
        self.token = token
        self.revision = archive.revision
        self.refreshed = now
    }

    func matches(_ archive: LoginArchive, grant: Data, force: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        !force && self.grant == grant && revision == archive.revision && token == archive.sourceToken &&
            now >= refreshed && now < refreshed.advanced(by: .seconds(300))
    }
}

enum DeviceLogins {
    static let group = "group.com.kelvin.ac.autofill"
    static func scope(_ account: String) -> String {
        SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func root() throws -> URL {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            else { throw LoginFailure.unavailable }
        return root
    }
    static func file(_ name: String) throws -> URL {
        try root().appendingPathComponent(name)
    }
    static func owner(_ lease: Data) throws -> String {
        guard lease.count == 101, let value = String(data: lease.prefix(64), encoding: .utf8),
              value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let uuid = String(data: lease.dropFirst(64).prefix(36), encoding: .utf8),
              UUID(uuidString: uuid) != nil, lease.last == 0 || lease.last == 1 else { throw LoginFailure.denied }
        return value
    }
    private static var grantQuery: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"kelvin.autofill.grant.v2",
         kSecAttrAccessGroup as String:group, kSecAttrAccount as String:"active"]
    }
    static func active() throws -> Data {
        let lease = try Data(contentsOf: file("active"))
        _ = try owner(lease)
        var q = grantQuery
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              result as? Data == lease else { throw LoginFailure.locked }
        return lease
    }
    static func query(_ scope: String) -> [String:Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"kelvin.autofill.v1",
         kSecAttrAccessGroup as String:group, kSecAttrAccount as String:scope]
    }
    static func unlock(_ scope: String, create: Bool) async throws -> SymmetricKey {
        let context = LAContext()
        defer { context.invalidate() }
        return try await withTaskCancellationHandler(operation: {
            do {
                guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Kelvin Vault · AutoFill") else { throw LoginFailure.denied }
            } catch let e as LAError where e.code == .userCancel || e.code == .appCancel || e.code == .systemCancel {
                throw LoginFailure.cancelled
            }
            try Task.checkCancellation()
            return try await offMain {
                var q = query(scope)
                q[kSecUseAuthenticationContext as String] = context
                q[kSecReturnData as String] = true
                var result: CFTypeRef?
                let status = SecItemCopyMatching(q as CFDictionary, &result)
                if status == errSecSuccess, let data = result as? Data, data.count == 32 { return SymmetricKey(data: data) }
                guard status == errSecItemNotFound, create, try LoginDisk.read(file(scope)) == nil,
                      let acl = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil)
                      else { throw LoginFailure.denied }
                let key = SymmetricKey(size: .bits256)
                var add = query(scope)
                add[kSecAttrAccessControl as String] = acl
                add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
                try Task.checkCancellation()
                guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw LoginFailure.unavailable }
                return key
            }
        }, onCancel: { context.invalidate() })
    }

    static func offMain<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated) { try Task.checkCancellation(); return try body() }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }
    private static func decrypt(_ bytes: Data, key: SymmetricKey, scope: String) throws -> LoginArchive {
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key, authenticating: Data(scope.utf8))
        var snapshot = try JSONDecoder().decode(LoginArchive.self, from: clear)
        guard Set(snapshot.entries.map(\.id)).count == snapshot.entries.count else { throw LoginFailure.unavailable }
        snapshot.expireDrafts()
        snapshot.sourceToken = Data(SHA256.hash(data: bytes))
        return snapshot
    }

    private static func store(_ archive: LoginArchive, old: Data?, scope: String, key: SymmetricKey,
                              lease: Data?) throws -> LoginArchive {
        var copy = archive
        copy.expireDrafts()
        copy.revision = UUID()
        let box = try AES.GCM.seal(JSONEncoder().encode(copy), using: key, authenticating: Data(scope.utf8))
        guard let data = box.combined else { throw LoginFailure.unavailable }
        copy.sourceToken = Data(SHA256.hash(data: data))
        try LoginDisk.install(data, at: file(scope), expected: old, authorize: {
            if let lease { guard try active() == lease, try owner(lease) == scope else { throw LoginFailure.changed } }
        }, prepare: { staged in
            var url = staged
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        })
        copy.needsDraftCleanup = false
        return copy
    }

    static func load(_ scope: String, key: SymmetricKey, lease: Data? = nil) async throws -> LoginArchive {
        try await offMain {
            let bytes = try LoginDisk.read(file(scope))
            if let lease { guard try active() == lease, try owner(lease) == scope else { throw LoginFailure.changed } }
            if let bytes { return try decrypt(bytes, key: key, scope: scope) }
            #if KELVIN_PROVIDER
            throw LoginFailure.notFound
            #else
            guard lease == nil else { throw LoginFailure.changed }
            // Materialize exactly one empty generation. A missing file during a
            // subsequent commit is never mistaken for a newly created vault.
            return try store(LoginArchive(), old: nil, scope: scope, key: key, lease: nil)
            #endif
        }
    }

    static func commit(_ archive: LoginArchive, scope: String, key: SymmetricKey, lease: Data? = nil) async throws -> LoginArchive {
        #if KELVIN_PROVIDER
        guard lease != nil else { throw LoginFailure.denied }
        #endif
        return try await offMain {
            guard let old = try LoginDisk.read(file(scope)), archive.sourceToken == Data(SHA256.hash(data: old))
            else { throw LoginFailure.changed }
            let previous = try decrypt(old, key: key, scope: scope)
            guard previous.revision == archive.revision else { throw LoginFailure.changed }
            try archive.validate(previous: previous)
            return try store(archive, old: old, scope: scope, key: key, lease: lease)
        }
    }

    private static func verify(_ snapshot: LoginArchive, scope: String, lease: Data?) throws {
        if let lease {
            guard try owner(lease) == scope, try active() == lease else { throw LoginFailure.changed }
        }
        guard let bytes = try LoginDisk.read(file(scope)), snapshot.sourceToken == Data(SHA256.hash(data: bytes))
        else { throw LoginFailure.changed }
    }
    static func current(_ snapshot: LoginArchive, scope: String, lease: Data) async throws {
        try await offMain { try verify(snapshot, scope: scope, lease: lease) }
    }

    // Serialize publications across the two processes. A failure to refresh
    // suggestions must not be mistaken for a failure to save the credential.
    private static func indexLock() async throws -> LoginFileLock {
        for _ in 0..<32 {
            try Task.checkCancellation()
            do { return try LoginFileLock(at: file("index.lock"), nonblocking: true) }
            catch LoginFailure.changed { try await Task.sleep(for: .milliseconds(40)) }
        }
        throw LoginFailure.changed
    }
    #if !KELVIN_PROVIDER
    private struct PublicationState: Sendable {
        var foreground = UUID()
        var receipt: LoginIndexReceipt?
    }
    private static let indexState = Mutex(PublicationState())

    static func forgetIndexReceipt() {
        indexState.withLock { $0 = PublicationState() }
    }

    // The app already holds an authenticated snapshot. A digest comparison
    // detects concurrent writes without decoding every secret just to copy one.
    static func checkVersion(_ archive: LoginArchive, scope: String) async throws {
        try await offMain { try verify(archive, scope: scope, lease: nil) }
    }

    static func newerSnapshot(than archive: LoginArchive, scope: String, key: SymmetricKey) async throws -> LoginArchive? {
        try await offMain {
            guard let bytes = try LoginDisk.read(file(scope)) else { throw LoginFailure.changed }
            if Data(SHA256.hash(data: bytes)) == archive.sourceToken { return nil }
            try Task.checkCancellation()
            return try decrypt(bytes, key: key, scope: scope)
        }
    }
    #endif

    static func refreshIndex(_ archive: LoginArchive, scope: String, lease: Data, force: Bool = false) async throws {
        let lock = try await indexLock()
        defer { withExtendedLifetime(lock) {} }
        try await current(archive, scope: scope, lease: lease)
        #if !KELVIN_PROVIDER
        let foreground = indexState.withLock { state -> UUID? in
            if state.receipt?.matches(archive, grant: lease, force: force) == true { return nil }
            state.receipt = nil
            return state.foreground
        }
        guard let foreground else { return }
        #endif
        var identities: [any ASCredentialIdentity] = []
        identities.reserveCapacity(archive.entries.count)
        for entry in archive.entries {
            try Task.checkCancellation()
            identities.append(contentsOf: entry.identities)
        }
        try Task.checkCancellation()
        guard try active() == lease else { throw LoginFailure.changed }
        try await ASCredentialIdentityStore.shared.replaceCredentialIdentities(identities)
        do { try await current(archive, scope: scope, lease: lease) }
        catch {
            if (try? active()) != lease {
                try? await ASCredentialIdentityStore.shared.removeAllCredentialIdentities()
            }
            throw error
        }
        #if !KELVIN_PROVIDER
        try Task.checkCancellation()
        indexState.withLock { state in
            if state.foreground == foreground { state.receipt = LoginIndexReceipt(archive, grant: lease) }
        }
        #endif
    }
    #if !KELVIN_PROVIDER
    // Keep a valid grant alive while Safari is interacting with the user.
    // A new authorization still has to decrypt and prove the full snapshot.
    private static let publication = Mutex(UUID())
    @MainActor static func publish(_ archive: LoginArchive, scope: String, key: SymmetricKey,
                                   cloudAllowed: Bool, force: Bool = false) async throws {
        let request = publication.withLock { $0 }
        let flag: UInt8 = cloudAllowed ? 1 : 0
        let existing = try await offMain { () -> Data? in
            guard let grant = try? active(), try owner(grant) == scope, grant.last == flag else { return nil }
            return grant
        }
        if let existing {
            guard publication.withLock({ $0 == request }) else { throw LoginFailure.changed }
            try await refreshIndex(archive, scope: scope, lease: existing, force: force)
            return
        }
        let lease = Data((scope + UUID().uuidString).utf8) + Data([flag])
        let confirmed = try await load(scope, key: key)
        try Task.checkCancellation()
        guard confirmed.revision == archive.revision, confirmed.sourceToken == archive.sourceToken else { throw LoginFailure.changed }
        try await offMain {
            try LoginDisk.critical(at: root()) {
                try publication.withLock { publication in
                    guard request == publication else { throw LoginFailure.changed }
                    publication = UUID()
                }
                try verify(confirmed, scope: scope, lease: nil)
                try Task.checkCancellation()
                var grant = grantQuery
                grant[kSecValueData as String] = lease
                grant[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                let cleared = SecItemDelete(grantQuery as CFDictionary)
                guard cleared == errSecSuccess || cleared == errSecItemNotFound,
                      SecItemAdd(grant as CFDictionary, nil) == errSecSuccess else { throw LoginFailure.unavailable }
                try lease.write(to: file("active"), options: [.atomic, .completeFileProtection])
            }
        }
        try await refreshIndex(confirmed, scope: scope, lease: lease, force: true)
    }

    @discardableResult static func disable() -> Bool {
        publication.withLock { $0 = UUID() }
        forgetIndexReceipt()
        func revokeGrant() -> Bool {
            let status = SecItemDelete(grantQuery as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let revoked = (try? LoginDisk.critical(at: root()) { () -> Bool in
            let cleared = revokeGrant()
            let removed = (try? FileManager.default.removeItem(at: file("active"))) != nil
            return cleared || removed
        }) ?? revokeGrant()
        Task {
            guard let lock = try? await indexLock() else { return }
            defer { withExtendedLifetime(lock) {} }
            guard (try? active()) == nil else { return }
            try? await ASCredentialIdentityStore.shared.removeAllCredentialIdentities()
        }
        return revoked
    }
    static func purge(_ account: String) throws {
        guard disable() else { throw LoginFailure.unavailable }
        let id = scope(account)
        try KelvinPasskeyBackup.destroyKeys(scope: id)
        try LoginDisk.critical(at: root()) {
            let status = SecItemDelete(query(id) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw LoginFailure.unavailable }
            let url = try file(id)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
    }
    #endif
}
