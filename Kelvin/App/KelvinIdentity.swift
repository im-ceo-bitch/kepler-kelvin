import SwiftUI
import NativeComposerKit
import KelvinPassKit
import AuthenticationServices
import CryptoKit
import Security
import UIKit
import CloudKit
import UniformTypeIdentifiers
import CommonCrypto
import Darwin
import SpyderIdentityKit

struct KelvinAccount: Codable, Equatable { let id: String; let email: String?; let provider: String }
struct KelvinSession: Codable, Equatable { let token: String; let account: KelvinAccount; var expiresAt: Int? = nil; var isLocal: Bool { account.provider == "local" && token.isEmpty } }
private struct KelvinAPIErrorBody: Decodable { let error: String }
private final class KelvinNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
struct KelvinCloudError: LocalizedError { let code: String; let status: Int; var errorDescription: String? { KelvinLanguage.text(code) } }
struct KelvinPreferences: Codable, Equatable, Sendable {
    // useHistory is a legacy snapshot field; normal chat always has working context.
    // Preserve old stored values for digest/revision compatibility.
    var language: String; var accent: String; var appearance: String; var useMemory: Bool; var useHistory: Bool; var useRelatedHistory: Bool? = nil; var suggestMemory: Bool? = nil
    static var defaults: Self { .init(language: KelvinLanguage.cloudCode(), accent: KelvinDesign.defaultAccent, appearance: "System", useMemory: false, useHistory: true) }
    static func read() -> Self { let d = UserDefaults.standard; return .init(language: KelvinLanguage.cloudCode(), accent: d.string(forKey: "kelvin.ui.accent") ?? KelvinDesign.defaultAccent, appearance: d.string(forKey: "kelvin.ui.appearance") ?? "System", useMemory: d.bool(forKey: "kelvin.context.memory"), useHistory: (d.object(forKey: "kelvin.context.history") as? Bool) ?? true, useRelatedHistory: d.bool(forKey: "kelvin.context.relatedHistory"), suggestMemory: d.bool(forKey: "kelvin.context.suggestions")) }
    func apply() { let d = UserDefaults.standard; KelvinLanguage.applyCloudCode(language, defaults: d); d.set(accent, forKey: "kelvin.ui.accent"); d.set(appearance, forKey: "kelvin.ui.appearance"); d.set(useMemory, forKey: "kelvin.context.memory"); d.set(useHistory, forKey: "kelvin.context.history"); d.set(useRelatedHistory ?? false, forKey: "kelvin.context.relatedHistory"); d.set(suggestMemory ?? false, forKey: "kelvin.context.suggestions") }
}
struct KelvinCloudSnapshot: Codable, Equatable, Sendable {
    let version: Int; let workspaces: [Workspace]; let records: [MemoryRecord]; let conversations: [Conversation]; let links: [MemoryLink]?; let deletedMemory: [MemoryDeletion]?; let preferences: KelvinPreferences
    init(state: MemoryState, preferences: KelvinPreferences) { version = state.version; workspaces = state.workspaces; records = state.records; conversations = state.conversations; links = state.links; deletedMemory = state.deletedMemory; self.preferences = preferences }
    var state: MemoryState { MemoryState(version: version, workspaces: workspaces, records: records, conversations: conversations, links: links, deletedMemory: deletedMemory) }
}
struct KelvinRemoteSnapshot: Decodable, Sendable { let revision: String; let snapshot: KelvinCloudSnapshot?; let unchanged: Bool? }
struct KelvinRevision: Decodable { let revision: String }
struct KelvinSyncMarker: Codable, Equatable, Sendable { let revision: String; let digest: String }
func kelvinBase64(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
func kelvinDigest(_ data: Data) -> String { kelvinBase64(Data(SHA256.hash(data: data))) }
func kelvinCanonical<T: Encodable>(_ value: T) throws -> Data { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return try e.encode(value) }
private func kelvinRandom() throws -> String { var data = Data(count: 32); let count = data.count; guard data.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }) == errSecSuccess else { throw KelvinError.denied }; return kelvinBase64(data) }

enum KelvinDeviceMetadata {
    // Hardware model identifier, not the user's personally named device.
    static func model() -> String {
        var info = utsname(); uname(&info)
        let capacity = MemoryLayout.size(ofValue: info.machine)
        let hardware = withUnsafePointer(to: &info.machine) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { String(cString: $0) }
        }
        let models: [String: String] = ["iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max", "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13", "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max"]
        return models[hardware] ?? (hardware.isEmpty ? "Unknown" : hardware)
    }
    @MainActor static func platform() -> String {
        let device = UIDevice.current
        return (device.userInterfaceIdiom == .pad ? "iPadOS" : "iOS") + " " + device.systemVersion
    }
    static var version: String { (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") + " (" + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") + ")" }
}

enum KelvinCloudAPI {
    private static let client: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.httpCookieStorage = nil; c.urlCredentialStorage = nil
        c.timeoutIntervalForRequest = 40; c.timeoutIntervalForResource = 90
        c.waitsForConnectivity = false
        return URLSession(configuration: c, delegate: KelvinNoRedirect(), delegateQueue: nil)
    }()
    static let base = URL(string: "https://api.kelvin.ac/v1/identity/")!
    struct Empty: Codable {}
    struct ResultOK: Decodable { let ok: Bool; let appleRevoked: Bool? }
    struct Challenge: Decodable { let id: String; let nonce: String }
    struct GoogleStart: Decodable { let url: URL }
    struct GoogleRequest: Encodable { let verifierHash: String }
    struct GoogleExchange: Encodable { let id: String; let code: String; let verifier: String }
    struct AppleExchange: Encodable { let id: String; let token: String }
    struct Upload: Encodable { let revision: String; let snapshot: KelvinCloudSnapshot }
    static func request<R: Decodable>(_ path: String, method: String = "GET", token: String? = nil, data: Data? = nil, revision: String? = nil, timeout: TimeInterval = 40) async throws -> R {
        var req = URLRequest(url: base.appendingPathComponent(path)); req.httpMethod = method; req.timeoutInterval = timeout; req.cachePolicy = .reloadIgnoringLocalCacheData
        if let revision { req.setValue(revision, forHTTPHeaderField: "X-Kelvin-Revision") }
        if let token {
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
            req.setValue(KelvinDeviceMetadata.model(), forHTTPHeaderField: "X-Kelvin-Device")
            let platform = await KelvinDeviceMetadata.platform()
            req.setValue(platform, forHTTPHeaderField: "X-Kelvin-Platform")
            req.setValue(KelvinDeviceMetadata.version, forHTTPHeaderField: "X-Kelvin-Version")
        }
        if let data { req.httpBody = data; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        try Task.checkCancellation()
        let (bytes, response) = try await KelvinBoundedHTTP.read(client, request: req, limit: 32 * 1024 * 1024)
        try Task.checkCancellation()
        guard bytes.count <= 32 * 1024 * 1024 else { throw KelvinError.budgetExceeded }
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https", http.url?.host == base.host else { throw KelvinError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw KelvinCloudError(code: (try? JSONDecoder().decode(KelvinAPIErrorBody.self, from: bytes).error) ?? "Kelvin HTTP \(http.statusCode)", status: http.statusCode) }
        return try JSONDecoder().decode(R.self, from: bytes)
    }
    static func post<B: Encodable, R: Decodable>(_ path: String, _ value: B, token: String? = nil, timeout: TimeInterval = 40) async throws -> R { try await request(path, method: "POST", token: token, data: kelvinCanonical(value), timeout: timeout) }
}
enum KelvinSessionStore {
    private struct BoundSession: Codable { let installation: UUID; let session: KelvinSession }
    private static let query: [String: Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.kelvin.ac.identity.v1",kSecAttrAccount as String:"session"]
    private static let migrationKey = "kelvin.identity.installation.v2"
    static let pendingSignoutKey = "kelvin.identity.pendingSignout.v1"
    // A session may expire during a background sync when there is no mounted
    // settings view. Invalidate the host immediately and persist a retry before
    // touching the shared grant. An old worker must not sign out a new account.
    static func recordExpiry(_ expired: KelvinSession) {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: "kelvin.identity.scope") == expired.account.id else { return }
        if let current = read(), current != expired { return }
        defaults.set(expired.account.id, forKey: pendingSignoutKey)
        defaults.removeObject(forKey: "kelvin.identity.scope")
        do { try completePendingSignout() }
        catch {
            // Keep the marker. The identity gate retries when the app unlocks.
        }
    }
    static func prepareAutoFill(for session: KelvinSession?) throws {
        // Only a valid, restored installation may retain its existing grant.
        if let session, let lease = try? DeviceLogins.active(),
           (try? DeviceLogins.owner(lease)) == DeviceLogins.scope(session.account.id),
           lease.last == (session.isLocal ? 0 : 1) { return }
        guard DeviceLogins.disable() else { throw KelvinError.denied }
    }
    static func completePendingSignout() throws {
        let defaults = UserDefaults.standard
        guard let account = defaults.string(forKey: pendingSignoutKey) else { return }
        guard UUID(uuidString: account) != nil, DeviceLogins.disable() else { throw KelvinError.denied }
        try clearProviderCredentials(account: account)
        try clear()
        defaults.removeObject(forKey: pendingSignoutKey)
    }
    static let pendingDeletionKey = "kelvin.identity.pendingDeletion.v1"
    static func completePendingDeletion() throws {
        let defaults = UserDefaults.standard
        guard let account = defaults.string(forKey: pendingDeletionKey) else { return }
        guard UUID(uuidString: account) != nil else { throw KelvinError.denied }
        try DeviceLogins.purge(account)
        for service in ["com.kelvin.ac.vault.v1." + account, "com.kelvin.ac.siwc.v1." + account, "com.kelvin.ac.mail.v1." + account] {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
            let result = SecItemDelete(q as CFDictionary)
            guard result == errSecSuccess || result == errSecItemNotFound else { throw KelvinError.denied }
        }
        let folder = KelvinAttachments.accountFolder(account)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("kelvin.") {
            if key.hasSuffix("." + account) || key.hasPrefix("kelvin.vault.favorites." + account + ".") ||
                key.hasPrefix("kelvin.vault.pinned." + account + ".") {
                defaults.removeObject(forKey: key)
            }
        }
        defaults.removeObject(forKey: KelvinPersonalContext.preferenceKey(account: account))
        if defaults.string(forKey: "kelvin.identity.local.id") == account { defaults.removeObject(forKey: "kelvin.identity.local.id") }
        try clear()
        defaults.removeObject(forKey: pendingDeletionKey)
    }

    private static var markerURL: URL { KelvinAttachments.base.appendingPathComponent("Installation", isDirectory: true).appendingPathComponent("id") }
    private static func marker() throws -> UUID? {
        do { return UUID(uuidString: try String(contentsOf: markerURL, encoding: .utf8)) }
        catch let e as NSError where e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoSuchFileError { return nil }
    }
    private static func writeMarker(_ id: UUID) throws {
        var folder = markerURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true; try folder.setResourceValues(values)
        try Data(id.uuidString.utf8).write(to: markerURL, options: [.atomic, .completeFileProtection])
        UserDefaults.standard.set(true, forKey: migrationKey)
    }
    private static func raw() throws -> Data? {
        var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = out as? Data else { throw KelvinError.denied }; return data
    }
    private static func valid(_ value: KelvinSession) -> Bool {
        guard UUID(uuidString: value.account.id) != nil else { return false }
        // expiresAt is decoded for compatibility with older payloads; it is not a local login timer.
        return value.isLocal || (value.account.provider != "local" && value.token.utf8.count == 43 && value.token.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95 })
    }
    // Delete only Kelvin-owned authentication material; do not touch vault keys,
    // independent Wallet credentials, or the light client's anti-rollback checkpoint.
    static func clearProviderCredentials(account: String? = nil) throws {
        var services = Set<String>()
        if let account { services.insert("com.kelvin.ac.siwc.v1." + account); services.insert("com.kelvin.ac.mail.v1." + account) }
        else {
            let search: [String: Any] = [kSecClass as String:kSecClassGenericPassword, kSecReturnAttributes as String:true, kSecMatchLimit as String:kSecMatchLimitAll]
            var out: CFTypeRef?; let status = SecItemCopyMatching(search as CFDictionary, &out)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KelvinError.denied }
            if status == errSecSuccess {
                guard let items = out as? [[String: Any]] else { throw KelvinError.denied }
                for item in items { if let service = item[kSecAttrService as String] as? String, service == "com.kelvin.ac.siwc.v1" || service.hasPrefix("com.kelvin.ac.siwc.v1.") || service.hasPrefix("com.kelvin.ac.mail.v1.") { services.insert(service) } }
            }
            services.insert("com.kelvin.ac.siwc.v1")
            services.insert("com.spyder.identitykit.v1.com.kelvin.ac.kelvin")
        }
        for service in services {
            let q: [String: Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service]
            let status = SecItemDelete(q as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KelvinError.denied }
        }
    }
    static func prepare() throws -> KelvinSession? {
        let defaults = UserDefaults.standard
        let id = try marker(), data = try raw()
        let bound = data.flatMap { try? JSONDecoder().decode(BoundSession.self, from: $0) }
        let legacy = data.flatMap { try? JSONDecoder().decode(KelvinSession.self, from: $0) }
        let candidate = bound?.session ?? legacy
        let allowed = KelvinInstallationPolicy.mayRestore(marker: id, binding: bound?.installation, migrated: defaults.bool(forKey: migrationKey), previousScope: defaults.string(forKey: "kelvin.identity.scope"), account: candidate?.account.id)
        if allowed, let candidate, valid(candidate) {
            if id == nil { try writeMarker(UUID()); try save(candidate) }
            return candidate
        }
        // No valid installation: invalidate every old account-scoped SIWC token
        // before establishing a new marker. Failure leaves the gate closed.
        if id == nil || bound != nil || legacy != nil || data != nil {
            defaults.removeObject(forKey: "kelvin.identity.scope")
            if id == nil || (bound != nil && bound?.installation != id) || candidate == nil { try clearProviderCredentials(); if id == nil { defaults.removeObject(forKey: "kelvin.identity.local.id") } }
            else if let account = candidate?.account.id { try clearProviderCredentials(account: account) }
            try clear()
            if id == nil { try writeMarker(UUID()) }
        }
        defaults.removeObject(forKey: "kelvin.identity.scope")
        return nil
    }
    // Read-only guard used by the protected document/export paths.
    static func read() -> KelvinSession? {
        do {
            guard UserDefaults.standard.string(forKey: pendingSignoutKey) == nil,
                  UserDefaults.standard.string(forKey: pendingDeletionKey) == nil,
                  let id = try marker(), let data = try raw(),
                  let bound = try? JSONDecoder().decode(BoundSession.self, from: data),
                  id == bound.installation, valid(bound.session),
                  UserDefaults.standard.string(forKey: "kelvin.identity.scope") == bound.session.account.id else { return nil }
            return bound.session
        } catch { return nil }
    }
    static func save(_ session: KelvinSession) throws {
        guard UserDefaults.standard.string(forKey: pendingSignoutKey) == nil,
              UserDefaults.standard.string(forKey: pendingDeletionKey) == nil,
              valid(session), let id = try marker() else { throw KelvinError.denied }
        try prepareAutoFill(for: nil)
        let data = try kelvinCanonical(BoundSession(installation: id, session: session))
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String:data,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as CFDictionary)
        if status == errSecItemNotFound { var q = query; q[kSecValueData as String] = data; q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly; guard SecItemAdd(q as CFDictionary,nil) == errSecSuccess else { throw KelvinError.denied } }
        else if status != errSecSuccess { throw KelvinError.denied }
    }
    static func clear() throws { let result = SecItemDelete(query as CFDictionary); guard result == errSecSuccess || result == errSecItemNotFound else { throw KelvinError.denied } }
}
@MainActor final class KelvinIdentity: ObservableObject {
    @Published private(set) var session: KelvinSession?
    @Published var working = false
    @Published var error = ""
    @Published var importLocal = false
    @Published var legalConsent = false
    private let browser = KelvinIdentityBrowser()
    @Published private(set) var installationReady = false
    private var validating = false
    init() { prepareInstallation() }
    func prepareInstallation() {
        guard !installationReady else { return }
        do {
            try KelvinSessionStore.completePendingSignout()
            try KelvinSessionStore.completePendingDeletion()
            let existing = try KelvinSessionStore.prepare()
            try KelvinSessionStore.prepareAutoFill(for: existing)
            installationReady = true; error = ""
            if let existing { activate(existing) }
            else { PassSIWCAccount.shared.resetForKelvinIdentity() }
        } catch { self.error = KelvinLanguage.text("Unable to prepare secure storage. Unlock your device and retry.") }
    }
    func validateSession() async {
        guard !validating, !working, let current = session, !current.isLocal else { return }
        validating = true; defer { validating = false }
        do {
            let account: KelvinAccount = try await KelvinCloudAPI.request("me", token: current.token)
            guard session == current, !working else { return }
            if account.id != current.account.id { expired() }
        } catch let failure as KelvinCloudError where failure.status == 401 {
            if session == current && !working { expired() }
        } catch { /* Temporary network failure is not proof of session expiry. */ }
    }
    private func activate(_ value: KelvinSession) {
        let defaults = UserDefaults.standard
        let account = value.account.id
        let returning = defaults.string(forKey: "kelvin.identity.scope") == account
        let stored = defaults.data(forKey: "kelvin.preferences." + account)
            .flatMap { try? JSONDecoder().decode(KelvinPreferences.self, from: $0) }
        var preferences = stored ?? .defaults
        // A returning profile may not yet have a cloud snapshot. Retain its local
        // selection (including an implicit legacy Black), never another account's.
        if returning, stored == nil {
            preferences.accent = defaults.string(forKey: "kelvin.ui.accent") ?? "Black"
        }
        defaults.set(account, forKey: "kelvin.identity.scope")
        preferences.apply()
        PassSIWCAccount.shared.resetForKelvinIdentity()
        session = value
    }
    private func accept(_ value: KelvinSession) throws { guard installationReady, session == nil, legalConsent else { throw KelvinError.denied }; try KelvinSessionStore.save(value); KelvinLegalDocument.recordAcceptance(account: value.account.id); legalConsent = false; if importLocal && !value.isLocal { UserDefaults.standard.set(true, forKey: "kelvin.import." + value.account.id) }; activate(value) }
    func startLocal() {
        guard installationReady, session == nil, !working, legalConsent else { return }
        do {
            // Keep the same local scope if the user returns to this device-only profile.
            let key = "kelvin.identity.local.id"
            let stored = UserDefaults.standard.string(forKey: key).flatMap { UUID(uuidString: $0) }
            let id = (stored ?? UUID()).uuidString.lowercased()
            UserDefaults.standard.set(id, forKey: key)
            try accept(KelvinSession(token: "", account: KelvinAccount(id: id, email: nil, provider: "local")))
        } catch { self.error = KelvinLanguage.text("Unable to prepare secure storage. Unlock your device and retry.") }
    }
    func acceptSpyder(_ value: KelvinSession) throws { guard session == nil else { throw KelvinError.denied }; try accept(value) }
    private func googleSession(reauthToken: String? = nil) async throws -> KelvinSession {
        let verifier = try kelvinRandom()
        let start: KelvinCloudAPI.GoogleStart = try await KelvinCloudAPI.post("google/start", KelvinCloudAPI.GoogleRequest(verifierHash: kelvinDigest(Data(verifier.utf8))))
        guard start.url.scheme == "https", start.url.host == "accounts.google.com" else { throw KelvinError.denied }
        let url = try await browser.google(start.url)
        let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let id = q.first(where: {$0.name == "id"})?.value, let code = q.first(where: {$0.name == "code"})?.value else { throw KelvinError.denied }
        return try await KelvinCloudAPI.post("google/exchange", KelvinCloudAPI.GoogleExchange(id: id, code: code, verifier: verifier), token: reauthToken)
    }
    private func appleSession(reauthToken: String? = nil) async throws -> (session: KelvinSession, code: String?) {
        let c: KelvinCloudAPI.Challenge = try await KelvinCloudAPI.post("apple/challenge", KelvinCloudAPI.Empty())
        let credential = try await browser.apple(nonce: c.nonce)
        let value: KelvinSession = try await KelvinCloudAPI.post("apple", KelvinCloudAPI.AppleExchange(id: c.id, token: credential.token), token: reauthToken)
        return (value, credential.code)
    }
    // OAuth cancellation is voluntary. Never surface raw transport or server errors in the login UI.
    private func loginFailure(_ failure: Error) -> String {
        if failure is CancellationError ||
            (failure as? ASAuthorizationError)?.code == .canceled ||
            (failure as? ASWebAuthenticationSessionError)?.code == .canceledLogin ||
            (failure as? URLError)?.code == .cancelled { return "" }
        if failure is URLError { return KelvinLanguage.text("Check connection") }
        return KelvinLanguage.text("Authentication was not completed.")
    }
    func google() async {
        guard installationReady, session == nil, !working, legalConsent else { return }
        working = true; error = ""; defer { working = false }
        do { let value = try await googleSession(); try accept(value) } catch { self.error = loginFailure(error) }
    }
    func apple() async {
        guard installationReady, session == nil, !working, legalConsent else { return }
        working = true; error = ""; defer { working = false }
        do { let value = try await appleSession(); try accept(value.session) } catch { self.error = loginFailure(error) }
    }
    private func revoke(_ token: String) async throws {
        do {
            let result: KelvinCloudAPI.ResultOK = try await KelvinCloudAPI.post("logout", KelvinCloudAPI.Empty(), token: token, timeout: 5)
            guard result.ok else { throw KelvinError.invalidResponse }
        } catch let e as KelvinCloudError where e.status == 401 { /* Already revoked. */ }
    }
    // Clear the scope before resetting the provider, so it cannot reload the departing account.
    // A missing scope also prevents Keychain restoration if deletion of the session item fails.
    private func finishSession(_ current: KelvinSession) {
        UserDefaults.standard.set(current.account.id, forKey: KelvinSessionStore.pendingSignoutKey)
        UserDefaults.standard.removeObject(forKey: "kelvin.identity.scope")
        PassSIWCAccount.shared.resetForKelvinIdentity()
        KelvinQuickRuntime.shared.retireSession(current)
        KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear()
        importLocal = false; legalConsent = false; session = nil
        do { try KelvinSessionStore.completePendingSignout() }
        catch { self.error = KelvinLanguage.text("Unable to clear local credentials. Unlock your device and retry."); installationReady = false }
    }
    func logout() async -> Bool {
        guard let current = session, !working else { return false }
        working = true; error = ""; defer { working = false }
        // Local sign-out is authoritative, even with no network. Do not keep a
        // second copy of the bearer token on disk for deferred revocation.
        finishSession(current)
        if !current.isLocal {
            do { try await revoke(current.token) }
            catch {
                if installationReady {
                    self.error = KelvinLanguage.text("Signed out on this device. Server session revocation could not be confirmed. Review active sessions when online.")
                }
            }
        }
        return true
    }
    // Only the matching account's newly authenticated token can authorize deletion.
    // Provider cancellation or a different account leaves the current profile and vault unchanged.
    private func freshSession(for current: KelvinSession) async throws -> (session: KelvinSession, code: String?) {
        switch current.account.provider {
        case "google": return (try await googleSession(reauthToken: current.token), nil)
        case "apple": return try await appleSession(reauthToken: current.token)
        case "spyder":
            let link: KelvinSpyderLink = try await KelvinCloudAPI.request("spyder/profile", token: current.token)
            guard let expected = link.identity_id else { throw KelvinError.denied }
            let client = try KelvinSpyderConfiguration.client()
            return (try await client.signIn(service: KelvinSpyderService<KelvinSession>(token: nil), expectedIdentity: expected), nil)
        default: throw KelvinError.denied
        }
    }
    func deleteCloudAccount() async -> Bool {
        guard let current = session, !working else { return false }
        working = true; error = ""; defer { working = false }
        var proof: KelvinSession?
        var appleRevoked: Bool?
        do {
            try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
            if !current.isLocal {
                let fresh = try await freshSession(for: current); proof = fresh.session
                guard fresh.session.account.id == current.account.id, session == current else { throw KelvinError.denied }
                var payload = ["confirmation": "DELETE_KELVIN_ACCOUNT"]
                if let code = fresh.code { payload["appleCode"] = code }
                let result: KelvinCloudAPI.ResultOK = try await KelvinCloudAPI.post("account/delete", payload, token: fresh.session.token)
                guard result.ok else { throw KelvinError.invalidResponse }; appleRevoked = result.appleRevoked
            }
        } catch {
            if let proof { try? await revoke(proof.token) }
            self.error = error.localizedDescription; return false
        }
        // Remote deletion committed (or device-only profile confirmed). Persist cleanup intent
        // before releasing the gate; retry cleanup on the next launch if Keychain/files are locked.
        UserDefaults.standard.set(current.account.id, forKey: KelvinSessionStore.pendingDeletionKey)
        finishSession(current)
        do {
            try KelvinSessionStore.completePendingDeletion()
            if installationReady { error = current.account.provider == "apple" && appleRevoked != true ? KelvinLanguage.text("Kelvin account deleted. Remove Kelvin from Sign in with Apple in Apple Account settings if authorization remains.") : "" }
        } catch {
            installationReady = false
            self.error = KelvinLanguage.text("Kelvin account deleted. Unlock your device to finish local cleanup.")
        }
        return true
    }

    func expired() {
        guard let current = session, !working else { return }
        error = KelvinLanguage.text("Session revoked. Sign in to restore Kelvin.")
        finishSession(current)
    }
}
@MainActor private final class KelvinIdentityBrowser: NSObject, ASWebAuthenticationPresentationContextProviding, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var web: ASWebAuthenticationSession?
    private var controller: ASAuthorizationController?
    private var anchor: UIWindow?
    private var attempt: UUID?
    private var timeout: Task<Void, Never>?
    private var googleContinuation: CheckedContinuation<URL, Error>?
    private var appleContinuation: CheckedContinuation<(token: String, code: String?), Error>?

    private func window() throws -> UIWindow {
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .filter({ $0.activationState == .foregroundActive }).flatMap(\.windows)
            .first(where: { $0.isKeyWindow && !$0.isHidden && $0.rootViewController != nil }) else { throw KelvinError.denied }
        return window
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor ?? ASPresentationAnchor() }
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { anchor ?? ASPresentationAnchor() }

    func google(_ url: URL) async throws -> URL {
        try Task.checkCancellation()
        guard attempt == nil else { throw KelvinError.busy }
        let window = try window(), id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                anchor = window; attempt = id; googleContinuation = continuation
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "kelvin-identity") { [weak self] url, error in
                    let result: Result<URL, Error>
                    if let url, url.scheme == "kelvin-identity", url.host == "oauth" { result = .success(url) }
                    else { result = .failure(error ?? KelvinError.denied) }
                    Task { @MainActor [weak self] in self?.finishGoogle(id, result) }
                }
                web = session
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = true
                guard session.canStart, session.start() else {
                    finishGoogle(id, .failure(KelvinError.denied), cancel: true); return
                }
                timeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    self?.finishGoogle(id, .failure(KelvinError.denied), cancel: true)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishGoogle(id, .failure(CancellationError()), cancel: true) }
        }
    }
    private func finishGoogle(_ id: UUID, _ result: Result<URL, Error>, cancel: Bool = false) {
        guard attempt == id, let continuation = googleContinuation else { return }
        let session = web
        googleContinuation = nil; web = nil; attempt = nil; anchor = nil
        timeout?.cancel(); timeout = nil
        if cancel { session?.cancel() }
        continuation.resume(with: result)
    }
    func apple(nonce: String) async throws -> (token: String, code: String?) {
        try Task.checkCancellation()
        guard attempt == nil else { throw KelvinError.busy }
        let window = try window(), id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(token: String, code: String?), Error>) in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                anchor = window; attempt = id; appleContinuation = continuation
                let request = ASAuthorizationAppleIDProvider().createRequest()
                request.requestedScopes = [.email]; request.nonce = nonce
                let c = ASAuthorizationController(authorizationRequests: [request])
                controller = c; c.delegate = self; c.presentationContextProvider = self
                timeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    self?.finishApple(id, .failure(KelvinError.denied))
                }
                c.performRequests()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishApple(id, .failure(CancellationError())) }
        }
    }
    private func finishApple(_ id: UUID, _ result: Result<(token: String, code: String?), Error>) {
        guard attempt == id, let continuation = appleContinuation else { return }
        appleContinuation = nil; controller = nil; attempt = nil; anchor = nil
        timeout?.cancel(); timeout = nil
        continuation.resume(with: result)
    }
    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard self.controller === controller, let id = attempt else { return }
        guard let value = authorization.credential as? ASAuthorizationAppleIDCredential,
              let data = value.identityToken, let token = String(data: data, encoding: .utf8) else {
            finishApple(id, .failure(KelvinError.invalidResponse)); return
        }
        finishApple(id, .success((token, value.authorizationCode.flatMap { String(data: $0, encoding: .utf8) })))
    }
    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        guard self.controller === controller, let id = attempt else { return }
        finishApple(id, .failure(error))
    }
}
@MainActor struct KelvinIdentityGate: View {
    @StateObject private var identity = KelvinIdentity()
    @State private var spyderSheet = false
    @State private var legalDocument: KelvinLegalDocument?
    @State private var languageSheet = false
    private enum EntryMethod { case apple, google, local }
    // The network definition ships in the signed bundle. Evaluate once per launch.
    private static let supportsSpyderEntry = KelvinSpyderConfiguration.issue == nil
    @State private var lastEntry: EntryMethod?
    @State private var startingEntry = false
    @State private var canImportLocal = false
    @Environment(\.verticalSizeClass) private var verticalSize
    @AccessibilityFocusState private var errorFocused: Bool
    @AppStorage(KelvinLanguage.preferenceKey) private var language = KelvinLanguage.system
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @State private var authorizedAccount: String?
    @State private var authorizing = false
    @State private var attempt = UUID()
    @State private var unlockFailed = false
    @State private var incomingDocument: KelvinExternalPass?
    @State private var incomingJob: Task<Void, Never>?
    @State private var incomingGeneration = UUID()
    @State private var loginTicket: KelvinImportTicket?
    @State private var incomingError = false
    var body: some View {
        Group {
            if !identity.installationReady {
                gatePanel {
                    KelvinWordmark(width: 145)
                    loginNotice
                    KelvinPrimaryButton(title: "Retry") { identity.prepareInstallation() }
                }
            } else if let session = identity.session {
                if authorizedAccount == session.account.id || !UserDefaults.standard.bool(forKey: "kelvin.vault.faceID." + session.account.id) {
                    KelvinInterfaceHost(session: session, identity: identity, incomingDocument: $incomingDocument).id(session.account.id)
                        .sheet(item: $loginTicket) { ticket in
                            KelvinLogins(state: KelvinQuickRuntime.shared.state(for: session), ticket: ticket)
                        }
                        .onAppear { if !UserDefaults.standard.bool(forKey: "kelvin.vault.faceID." + session.account.id) { authorizedAccount = session.account.id; try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("KelvinPassPreview", isDirectory: true)) } }

                } else {
                    gatePanel {
                        Image(systemName: "faceid").font(.largeTitle).accessibilityHidden(true)
                        Text("Unlock Kelvin Pass").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                        if unlockFailed {
                            Text("Authentication was not completed.").font(.subheadline).foregroundStyle(.secondary)
                        }
                        if authorizing {
                            ProgressView().frame(minHeight: 52).accessibilityLabel(Text("Unlock"))
                        } else {
                            KelvinPrimaryButton(title: "Unlock") { unlock() }
                        }
                    }.onAppear { unlock() }
                }
            } else {
                loginContent.sheet(isPresented: $spyderSheet) { KelvinSpyderSheet(identity: identity, linking: false) }
                    .sheet(item: $legalDocument) { document in
                        NavigationStack { KelvinLegalPage(document: document).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { legalDocument = nil } } } }
                    }
                    .sheet(isPresented: $languageSheet) { loginLanguagePage }
            }
        }
        .onContinueUserActivity(ASCredentialExchangeActivity) { activity in
            guard loginTicket == nil, let token = activity.userInfo?[ASCredentialImportToken] as? UUID else { return }
            loginTicket = KelvinImportTicket(id: token)
        }
        .onChange(of: identity.session?.account.id) { old, new in
            lastEntry = nil
            if old != nil && old != new { loginTicket = nil }
        }
        .onOpenURL { url in receiveExternalDocument(url) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            loginTicket = nil; clearIncomingDocument(); attempt = UUID(); authorizing = false; unlockFailed = false
            if let id = identity.session?.account.id, UserDefaults.standard.bool(forKey: "kelvin.vault.faceID." + id) { authorizedAccount = nil }
            KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear()
        }
        .alert("Kelvin", isPresented: $incomingError) {
            Button("OK", role: .cancel) { incomingError = false }
        } message: { Text("Invalid or unsupported Kelvin Pass document.") }

        .onChange(of: phase) { _, value in
            if value == .background { clearIncomingDocument(); if let id = identity.session?.account.id, UserDefaults.standard.bool(forKey: "kelvin.vault.faceID." + id) { authorizedAccount = nil }; attempt = UUID(); authorizing = false; unlockFailed = false; KelvinMarkdownCache.shared.clear(); KelvinThumbnailCache.shared.clear() }
            if value == .active { identity.prepareInstallation(); if !unlockFailed { unlock() }; Task { await identity.validateSession() } }
        }
        .onChange(of: identity.session?.account.id) { previous, next in if previous != nil && previous != next { clearIncomingDocument() }; authorizedAccount = nil; attempt = UUID(); authorizing = false; unlockFailed = false; unlock() }
    }
    private func clearIncomingDocument() {
        incomingGeneration = UUID(); incomingJob?.cancel(); incomingJob = nil
        incomingDocument = nil; incomingError = false
    }
    private func receiveExternalDocument(_ url: URL) {
        // Never intercept OAuth or remote links; accept one bounded request at a time.
        guard url.isFileURL, incomingDocument == nil, incomingJob == nil else { return }
        let generation = UUID(); incomingGeneration = generation
        let account = identity.session?.account.id
        incomingError = false
        // Acquire the provider scope before leaving the URL delivery callback.
        let scoped = url.startAccessingSecurityScopedResource()
        incomingJob = Task { @MainActor in
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                if incomingGeneration == generation { incomingJob = nil }
            }
            do {
                let incoming = try await Task.detached(priority: .userInitiated) {
                    let temporary = try KelvinVaultFileReader.read(url, workspace: UUID())
                    return try KelvinExternalPass(filename: temporary.title, bytes: temporary.bytes)
                }.value
                try Task.checkCancellation()
                guard incomingGeneration == generation, account == nil || account == identity.session?.account.id else { return }
                incomingDocument = incoming
            } catch {
                guard !Task.isCancelled, incomingGeneration == generation else { return }
                incomingError = true
            }
        }
    }
    private func unlock() {
        guard phase == .active, let id = identity.session?.account.id, authorizedAccount != id, !authorizing else { return }
        let token = UUID(); attempt = token; authorizing = true; unlockFailed = false
        // Remove an abandoned preview copy after a previous process termination.
        try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("KelvinPassPreview", isDirectory: true))
        if !UserDefaults.standard.bool(forKey: "kelvin.vault.faceID." + id) { authorizedAccount = id; authorizing = false; return }
        Task { @MainActor in
            defer { if attempt == token { authorizing = false } }
            do {
                try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
                guard attempt == token, identity.session?.account.id == id, phase != .background, UIApplication.shared.isProtectedDataAvailable else { return }
                authorizedAccount = id
            } catch { if attempt == token { unlockFailed = true } }
        }
    }
    private func gatePanel<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView {
            VStack(spacing: 18, content: content)
                .multilineTextAlignment(.center)
                .padding(KelvinDesign.pageInset)
                .frame(maxWidth: KelvinDesign.Layout.readableWidth)
                .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .background(KelvinDesign.background)
    }

    private var loginContent: some View {
        ScrollView {
            VStack(spacing: 0) {
                HStack {
                    Spacer(minLength: 0)
                    Button { languageSheet = true } label: {
                        Image(systemName: "globe")
                            .font(.title2)
                            .frame(minWidth: KelvinDesign.target, minHeight: KelvinDesign.target)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(KelvinPressStyle())
                    .accessibilityLabel(Text("Language"))
                    .accessibilityValue(Text(verbatim: KelvinLanguage.available().first(where: { $0.id == language })?.nativeName ?? KelvinLanguage.text("System Default", locale: locale)))
                }
                VStack(spacing: 10) {
                    KelvinWordmark(width: verticalSize == .compact ? 108 : 140)
                        .accessibilityAddTraits(.isHeader)
                    Text("Your protected personal space.").font(KelvinDesign.TypeScale.row)
                        .foregroundStyle(KelvinDesign.secondaryLabel).multilineTextAlignment(.center)
                }
                .padding(.top, verticalSize == .compact ? 0 : 18)
                .padding(.bottom, verticalSize == .compact ? 16 : 32)
                if lastEntry == nil && !identity.error.isEmpty { loginNotice.padding(.bottom, 12) }
                consentSection
                if canImportLocal {
                    Toggle("Import existing local chats into an empty Kelvin Cloud account", isOn: $identity.importLocal)
                        .font(KelvinDesign.TypeScale.detail).padding(.bottom, 12)
                }
                VStack(spacing: 10) {
                    entryButton(.apple, title: "Continue with Apple")
                    entryButton(.google, title: "Continue with Google")
                    if Self.supportsSpyderEntry {
                        Button {
                            guard identity.legalConsent, !startingEntry, !identity.working else { return }
                            lastEntry = nil
                            identity.error = ""
                            spyderSheet = true
                        } label: {
                            Label("Continue with Spyder ID", systemImage: "fingerprint")
                                .modifier(EntrySurface(primary: false))
                        }.buttonStyle(KelvinPressStyle(scales: false))
                    }
                    VStack(spacing: 2) {
                        Button {
                            guard identity.legalConsent, !startingEntry, !identity.working else { return }
                            lastEntry = .local
                            identity.error = ""
                            identity.startLocal()
                        } label: {
                            Text("Continue without an account")
                                .font(KelvinDesign.TypeScale.action)
                                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: KelvinDesign.target)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(KelvinPressStyle(scales: false))
                        .accessibilityIdentifier("kelvin.entry.local")
                        if lastEntry == .local && !identity.error.isEmpty { loginNotice }
                    }
                }.disabled(!identity.legalConsent || identity.working)
                Text("No account or internet required. Your Vault stays on this device.")
                    .font(.footnote).foregroundStyle(KelvinDesign.secondaryLabel).multilineTextAlignment(.center)
            }
            .padding(.horizontal, KelvinDesign.pageInset)
            .padding(.vertical, 12)
            .frame(maxWidth: KelvinDesign.Layout.readableWidth).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .background(KelvinDesign.background)
        .disabled(identity.working || startingEntry)
        .onChange(of: identity.error) { _, error in errorFocused = !error.isEmpty }
        .task {
            let available = await Task.detached(priority: .utility) {
                FileManager.default.fileExists(atPath: KelvinAttachments.legacyMemory.path)
            }.value
            guard !Task.isCancelled else { return }
            canImportLocal = available && UserDefaults.standard.string(forKey: "kelvin.legacy.importedBy") == nil
            if !canImportLocal { identity.importLocal = false }
        }
    }

    private var consentSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { identity.legalConsent.toggle() } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: identity.legalConsent ? "checkmark.square.fill" : "square")
                        .font(.title3).foregroundStyle(identity.legalConsent ? Color.accentColor : Color.secondary)
                        .accessibilityHidden(true)
                    Text("I accept the Privacy Policy and Terms of Use")
                        .font(KelvinDesign.TypeScale.detail).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }.frame(minHeight: KelvinDesign.target).contentShape(Rectangle())
            }.buttonStyle(KelvinPressStyle(scales: false))
                .accessibilityAddTraits(identity.legalConsent ? .isSelected : [])
                .accessibilityIdentifier("kelvin.entry.consent")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 20) { legalButtons }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 0) { legalButtons }
            }
        }.padding(.bottom, 12)
    }

    private var legalButtons: some View {
        ForEach(KelvinLegalDocument.allCases) { document in
            Button { legalDocument = document } label: {
                Text(LocalizedStringKey(document.title))
                    .font(.footnote.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: KelvinDesign.target)
                    .contentShape(Rectangle())
            }
        }
    }

    private struct EntrySurface: ViewModifier {
        let primary: Bool
        @Environment(\.dynamicTypeSize) private var dynamicType
        @Environment(\.isEnabled) private var enabled
        func body(content: Content) -> some View {
            let shape = RoundedRectangle(cornerRadius: dynamicType.isAccessibilitySize ? KelvinDesign.smallRadius : KelvinDesign.Layout.rowHeight / 2, style: .continuous)
            content.font(KelvinDesign.TypeScale.action).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, KelvinDesign.Layout.gutter).padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: KelvinDesign.Layout.rowHeight)
                .foregroundStyle(enabled ? (primary ? KelvinDesign.background : KelvinDesign.foreground) : KelvinDesign.secondaryLabel)
                .background(enabled && primary ? KelvinDesign.foreground : KelvinDesign.surface, in: shape)
                .contentShape(shape)
        }
    }

    @ViewBuilder private func entryButton(_ method: EntryMethod, title: LocalizedStringKey) -> some View {
        let loading = lastEntry == method && (startingEntry || identity.working)
        Button {
            guard !startingEntry, !identity.working, identity.legalConsent else { return }
            lastEntry = method
            startingEntry = true
            identity.error = ""
            Task { @MainActor in
                defer { startingEntry = false }
                if method == .apple { await identity.apple() }
                else { await identity.google() }
            }
        } label: {
            HStack(spacing: 9) {
                Group {
                    if loading { ProgressView().tint(KelvinDesign.foreground) }
                    else if method == .apple { Image(systemName: "apple.logo") }
                    else { Text(verbatim: "G").bold() }
                }.accessibilityHidden(true)
                Text(title)
            }.modifier(EntrySurface(primary: method == .apple))
        }
        .buttonStyle(KelvinPressStyle(scales: false, dimsDisabled: false))
        .accessibilityLabel(Text(title))
        .accessibilityValue(loading ? Text("Connecting securely…") : Text(verbatim: ""))
        if lastEntry == method && !loading && !identity.error.isEmpty { loginNotice }
    }

    private var loginNotice: some View {
        Text(verbatim: identity.error)
            .font(.subheadline.weight(.medium)).foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.center).accessibilityFocused($errorFocused)
    }

    private var loginLanguagePage: some View {
        NavigationStack {
            List {
                Section {
                    loginLanguageOption(KelvinLanguage.system, title: KelvinLanguage.text("System Default", locale: locale))
                    ForEach(KelvinLanguage.available()) { option in
                        loginLanguageOption(option.id, title: option.nativeName)
                    }
                } footer: { Text("Language is saved on this device.") }
            }
            .navigationTitle("Language")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { languageSheet = false }
                }
            }
        }
    }
    private func loginLanguageOption(_ code: String, title: String) -> some View {
        let selection = KelvinLanguage.available().contains { $0.id == language } ? language : KelvinLanguage.system
        let selected = selection == code
        return Button {
            language = code
            languageSheet = false
        } label: {
            HStack {
                Text(verbatim: title).foregroundStyle(.primary)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(KelvinPressStyle(scales: false, dimsDisabled: false)).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

enum KelvinAttachments {
    static var base: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kelvin", isDirectory: true) }
    static var legacyMemory: URL { base.appendingPathComponent("memory-v1.enc") }
    static func accountFolder(_ account: String) -> URL { base.appendingPathComponent("Accounts", isDirectory: true).appendingPathComponent(account, isDirectory: true) }
    static func path(_ item: KelvinAttachment, account: String) -> URL { accountFolder(account).appendingPathComponent("Attachments", isDirectory: true).appendingPathComponent(item.id.uuidString) }
    static func exists(_ item: KelvinAttachment, account: String) -> Bool { FileManager.default.fileExists(atPath: path(item, account: account).path) }
    private static let maximumBytes = 100 * 1024 * 1024
    static func importFile(_ url: URL, account: String) throws -> KelvinAttachment {
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<KelvinAttachment, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { source in
            result = Result {
                let values = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentTypeKey])
                guard values.isRegularFile == true, let size = values.fileSize, size >= 0, size <= maximumBytes else { throw KelvinError.invalidInput }
                let item = KelvinAttachment(name: url.lastPathComponent, byteCount: size, type: values.contentType?.identifier ?? "public.data", sha256: "")
                let digest = try copyVerified(source, item: item, account: account, expectedDigest: nil)
                return KelvinAttachment(id: item.id, name: item.name, byteCount: size, type: item.type, sha256: digest)
            }
        }
        if let coordinationError { if let item = try? result?.get() { try? FileManager.default.removeItem(at: path(item, account: account)) }; throw coordinationError }
        guard let result else { throw KelvinError.invalidInput }
        return try result.get()
    }
    private static func copyVerified(_ source: URL, item: KelvinAttachment, account: String, expectedDigest: String?) throws -> String {
        guard item.byteCount >= 0, item.byteCount <= maximumBytes else { throw KelvinError.budgetExceeded }
        let target = path(item, account: account)
        var folder = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true; try folder.setResourceValues(values)
        var hash = SHA256(); var digest = ""
        try KelvinBoundedFile.copy(source, to: target, expected: item.byteCount, limit: maximumBytes, consumeChunk: { hash.update(data: $0) }, validate: {
            digest = kelvinBase64(Data(hash.finalize()))
            if let expectedDigest, digest != expectedDigest { throw KelvinError.invalidResponse }
        })
        return digest
    }
    static func recordID(_ item: KelvinAttachment, account: String) -> CKRecord.ID { CKRecord.ID(recordName: account + "-" + item.id.uuidString) }
    static var container: CKContainer { CKContainer(identifier: "iCloud.com.kelvin.ac") }
    static func upload(_ item: KelvinAttachment, account: String) async throws {
        let cloud = container
        guard try await cloud.accountStatus() == .available else {
            throw KelvinError.noCredential
        }
        let db = cloud.privateCloudDatabase
        let id = recordID(item, account: account)
        // Only a missing record permits creation. Never overwrite a conflicting asset.
        let existing: CKRecord?
        do {
            existing = try await db.record(for: id)
        } catch let error as CKError where error.code == .unknownItem {
            existing = nil
        }
        if let existing {
            guard existing["sha256"] as? String == item.sha256 else {
                throw KelvinError.invalidResponse
            }
            return
        }
        let url = path(item, account: account)
        guard exists(item, account: account) else { throw KelvinError.missingRecord }
        let record = CKRecord(recordType: "KelvinAttachment", recordID: id)
        record["sha256"] = item.sha256 as CKRecordValue
        record["asset"] = CKAsset(fileURL: url)
        _ = try await db.save(record)
    }
    static func download(_ item: KelvinAttachment, account: String) async throws {
        guard try await container.accountStatus() == .available else { throw KelvinError.noCredential }
        let record = try await container.privateCloudDatabase.record(for: recordID(item, account: account))
        guard record["sha256"] as? String == item.sha256, let asset = record["asset"] as? CKAsset, let url = asset.fileURL else { throw KelvinError.invalidResponse }
        _ = try await KelvinBackground.run { try copyVerified(url, item: item, account: account, expectedDigest: item.sha256) }
        try Task.checkCancellation()
    }
}
@MainActor struct KelvinAttachmentRow: View {
    let item: KelvinAttachment; let account: String
    @State private var working = false; @State private var notice = ""; @State private var available = false; @State private var shareURL: URL?
    var body: some View { VStack(alignment: .leading, spacing: 8) { HStack { KelvinFileIcon(identity: .init(name: item.name, mediaType: item.type), size: 48); VStack(alignment: .leading) { Text(item.name).lineLimit(2); KelvinLocalizedByteCount(bytes: Int64(item.byteCount)).font(.caption).foregroundStyle(.secondary) }; Spacer(); if working { ProgressView() } }; if available { Button("Save to iCloud", systemImage: "icloud.and.arrow.up") { run(upload: true) }; if let shareURL { ShareLink(item: shareURL) { Label("Open / export file", systemImage: "square.and.arrow.up") } } else { Button("Prepare file for export", systemImage: "square.and.arrow.up") { do { let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); let target = folder.appendingPathComponent(URL(fileURLWithPath: item.name).lastPathComponent); try FileManager.default.copyItem(at: KelvinAttachments.path(item, account: account), to: target); shareURL = target } catch { notice = error.localizedDescription } } } } else { Button("Download from iCloud", systemImage: "icloud.and.arrow.down") { run(upload: false) } }; if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.secondary) } }.padding(12).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18)).disabled(working).onAppear { available = KelvinAttachments.exists(item, account: account) }.onDisappear { if let shareURL { try? FileManager.default.removeItem(at: shareURL.deletingLastPathComponent()); self.shareURL = nil } } }
    private func run(upload: Bool) { working = true; notice = ""; Task { defer { working = false }; do { if upload { try await KelvinAttachments.upload(item, account: account); notice = "Saved to iCloud" } else { try await KelvinAttachments.download(item, account: account); available = true; notice = "Downloaded" } } catch { notice = error.localizedDescription } } }
}

// Vault transport is isolated from ordinary Kelvin Cloud snapshots and every model client.
struct KelvinVaultRemote: Decodable, Sendable { let revision: Int; let ciphertext: String? }
struct KelvinVaultUpload: Encodable { let revision: Int; let ciphertext: String }
struct KelvinVaultRevision: Decodable { let revision: Int }
struct KelvinVaultDeviceKey: Codable, Sendable {
    let enclave: Data
    let ephemeral: Data
    let wrappedRoot: Data
    var revision: Int
    var digest: String?
}
enum KelvinVaultCrypto {
    static func decode(_ value: String) throws -> Data {
        let raw = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padded = raw + String(repeating: "=", count: (4 - raw.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), kelvinBase64(data) == value else { throw KelvinError.invalidInput }
        return data
    }
    static func recoveryCode() -> String {
        let root = SymmetricKey(size: .bits256)
        return "KVC1-" + kelvinBase64(root.withUnsafeBytes { Data($0) })
    }
    static func root(_ code: String) throws -> Data {
        let clean = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.hasPrefix("KVC1-"), clean.count == 48 else { throw KelvinError.invalidInput }
        let data = try decode(String(clean.dropFirst(5)))
        guard data.count == 32 else { throw KelvinError.invalidInput }; return data
    }
    private static func wrapAAD(_ account: String) -> Data { Data(("kelvin-vault-device-v1:" + account).utf8) }
    private static func payloadAAD(_ account: String, _ revision: Int) -> Data { Data(("kelvin-vault-cloud-v1:" + account + ":" + String(revision)).utf8) }
    private static func payloadKey(_ root: Data, _ account: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: root), salt: Data(account.utf8), info: Data("kelvin-vault-payload-v1".utf8), outputByteCount: 32)
    }
    static func protect(_ root: Data, account: String, revision: Int, digest: String?) throws -> KelvinVaultDeviceKey {
        guard root.count == 32, SecureEnclave.isAvailable,
              let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .privateKeyUsage, nil) else { throw KelvinError.denied }
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: control)
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let shared = try ephemeral.sharedSecretFromKeyAgreement(with: enclave.publicKey)
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: wrapAAD(account), sharedInfo: Data("wrap".utf8), outputByteCount: 32)
        guard let combined = try AES.GCM.seal(root, using: key, authenticating: wrapAAD(account)).combined else { throw KelvinError.denied }
        return .init(enclave: enclave.dataRepresentation, ephemeral: ephemeral.publicKey.x963Representation, wrappedRoot: combined, revision: revision, digest: digest)
    }
    static func unprotect(_ record: KelvinVaultDeviceKey, account: String) throws -> Data {
        let enclave = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: record.enclave)
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: record.ephemeral)
        let shared = try enclave.sharedSecretFromKeyAgreement(with: peer)
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: wrapAAD(account), sharedInfo: Data("wrap".utf8), outputByteCount: 32)
        let root = try AES.GCM.open(AES.GCM.SealedBox(combined: record.wrappedRoot), using: key, authenticating: wrapAAD(account))
        guard root.count == 32 else { throw KelvinError.denied }; return root
    }
    static func seal(_ snapshot: VaultCloudSnapshot, root: Data, account: String, revision: Int) throws -> String {
        let bytes = try kelvinCanonical(snapshot.validated())
        guard bytes.count <= VaultCloudSnapshot.maximumBytes else { throw KelvinError.budgetExceeded }
        guard let combined = try AES.GCM.seal(bytes, using: payloadKey(root, account), authenticating: payloadAAD(account, revision)).combined else { throw KelvinError.denied }
        return kelvinBase64(combined)
    }
    static func open(_ remote: KelvinVaultRemote, root: Data, account: String) throws -> VaultCloudSnapshot {
        guard remote.revision >= 0, remote.revision < Int.max - 1 else { throw KelvinError.invalidResponse }
        if remote.revision == 0 { guard remote.ciphertext == nil else { throw KelvinError.invalidResponse }; return .init(items: [], deleted: []) }
        guard let ciphertext = remote.ciphertext, ciphertext.utf8.count <= 700 * 1024 else { throw KelvinError.invalidResponse }
        let data = try decode(ciphertext)
        guard data.count <= VaultCloudSnapshot.maximumBytes + 28 else { throw KelvinError.invalidResponse }
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: payloadKey(root, account), authenticating: payloadAAD(account, remote.revision))
        return try JSONDecoder().decode(VaultCloudSnapshot.self, from: bytes).validated()
    }
}

// Local legal documents: available before authentication and without an internet connection.
enum KelvinLegalDocument: String, CaseIterable, Identifiable {
    case privacy, terms
    var id: String { rawValue }
    static let version = "1.0"
    var title: String { self == .privacy ? "Privacy Policy" : "Terms of Use" }
    var symbol: String { self == .privacy ? "lock.shield" : "doc.text" }
    static func recordAcceptance(account: String, defaults: UserDefaults = .standard, date: Date = Date()) {
        // Per-account local receipt. This is not a server-side or external-AI consent record.
        defaults.set(["privacyVersion": version, "termsVersion": version, "acceptedAt": ISO8601DateFormatter().string(from: date)], forKey: "kelvin.legal.acceptance." + account)
    }
    func sections(russian: Bool) -> [(String, String)] {
        switch (self, russian) {
        case (.privacy, false): return [
            ("Scope", "This policy explains how Kelvin handles information in its device-only profile, Kelvin Cloud, protected Vault, account sign-in and optional service connections."),
            ("Account and sessions", "When you sign in, Kelvin uses an account identifier, sign-in method and, where supplied, email address from Apple or Google. Spyder ID uses public identity and device information and signed proofs. Kelvin Cloud maintains account and session records to authenticate you, restore access, manage devices and revoke sessions. A device-only profile does not require a cloud account."),
            ("Protected Vault", "Passwords, notes, protected documents and related search and organization operations are handled locally. Kelvin uses protected device storage and offers optional Face ID protection. If you enable encrypted Vault synchronization, encrypted records are sent to Kelvin Cloud. Keep your recovery information safe. Local processing does not mean that every feature of Kelvin works without a network."),
            ("Cloud and attachments", "Cloud accounts synchronize ordinary chat history, memory, contexts and preferences with Kelvin Cloud. Attachments saved to your private iCloud use Apple CloudKit. Data you deliberately export or share is handled by the destination you choose. Cloud storage and service connections are separate from Vault processing."),
            ("ChatGPT and other services", "Connecting ChatGPT is optional. Kelvin presents a review step for ordinary messages sent from the main Kelvin Pass chat. The text you confirm may be sent to OpenAI; a connection test may send a fixed verification message. Other chat features may use chat context or approved memory depending on your settings. Do not include passwords, recovery phrases or other confidential information in external AI messages. OpenAI, Apple and Google handle information under their own policies. The checkbox at sign-in does not authorize sending personal data to external AI."),
            ("Spyder ID and public information", "Spyder ID can involve verification against a blockchain network. Public identity identifiers, device public keys and registered names may be visible on that network and may not be erasable. Kelvin processes recovery words locally during supported recovery or registration flows and does not intentionally upload or retain those words. Do not share them with any other party."),
            ("Permissions and controls", "Microphone and speech recognition permissions are used for voice input. Face ID is optional; Kelvin receives an authentication result, not your biometric template. You can manage permissions in iOS Settings and disconnect optional services or change memory and sync settings inside Kelvin."),
            ("Retention and deletion", "Account and synchronized data are maintained while the account is in use. Sign out to revoke the current session or use account settings to revoke other sessions. To request account deletion, open Settings, My profile, Delete Kelvin Cloud account and confirm your identity. Device-only profiles can be deleted there as well. Account deletion does not automatically erase independent Spyder network records, provider histories, separately saved iCloud files or exported copies. Manage those directly with the relevant service. Backups and service logs may follow separate retention schedules."),
            ("Security and your choices", "Kelvin uses security controls to protect stored data and account access. No storage or network system is risk-free. You can stop using optional services, revoke system permissions or delete your profile. Existing data sent to another provider is subject to that provider’s deletion controls."),
        ]
        case (.privacy, true): return [
            ("Область действия", "Политика объясняет, как Kelvin обрабатывает информацию в локальном профиле, Kelvin Cloud, защищённом Vault, при входе в аккаунт и подключении дополнительных сервисов."),
            ("Аккаунт и сессии", "При входе Kelvin использует идентификатор аккаунта, способ авторизации и, если предоставлен, адрес электронной почты от Apple или Google. Spyder ID использует публичные сведения об идентификаторе и устройстве, а также подписанные доказательства. Kelvin Cloud хранит записи аккаунта и сессий для авторизации, восстановления доступа, управления устройствами и отзыва сессий. Локальный профиль не требует облачного аккаунта."),
            ("Защищённое хранилище Vault", "Пароли, заметки, защищённые документы, их поиск и организация обрабатываются локально. Kelvin использует защищённое хранилище устройства и предлагает дополнительную защиту Face ID. Если включить зашифрованную синхронизацию Vault, зашифрованные записи передаются в Kelvin Cloud. Храните данные восстановления в безопасном месте. Локальная обработка не означает, что все функции Kelvin работают без сети."),
            ("Облако и вложения", "Облачные аккаунты синхронизируют обычную историю чатов, память, контексты и настройки с Kelvin Cloud. Вложения, сохранённые в личном iCloud, используют Apple CloudKit. Данные, которые вы намеренно экспортируете или отправляете, обрабатываются выбранным получателем. Облачное хранение и подключения сервисов отделены от обработки Vault."),
            ("ChatGPT и другие сервисы", "Подключение ChatGPT необязательно. В основном чате Kelvin Pass перед отправкой обычного сообщения отображается экран проверки текста. Подтверждённый текст может быть передан OpenAI; тест подключения может отправить фиксированное проверочное сообщение. Другие функции чатов могут использовать контекст или одобренную память в зависимости от настроек. Не вводите пароли, фразы восстановления и другую конфиденциальную информацию в сообщения внешнему ИИ. OpenAI, Apple и Google обрабатывают информацию согласно своим политикам. Галочка при входе не разрешает передачу персональных данных внешнему ИИ."),
            ("Spyder ID и публичные сведения", "Spyder ID может использовать проверку в блокчейн-сети. Публичные идентификаторы, открытые ключи устройств и зарегистрированные имена могут быть видны в сети и не подлежать удалению. Kelvin обрабатывает слова восстановления локально при поддерживаемом восстановлении или регистрации и не предусматривает их загрузку или хранение. Не передавайте эти слова другим лицам."),
            ("Разрешения и управление", "Разрешения на микрофон и распознавание речи используются для голосового ввода. Face ID необязателен; Kelvin получает результат авторизации, а не биометрический шаблон. Разрешениями можно управлять в настройках iOS, а дополнительными сервисами, памятью и синхронизацией — в Kelvin."),
            ("Хранение и удаление", "Данные аккаунта и синхронизации сохраняются во время использования аккаунта. Выход отзывает текущую сессию; другие сессии можно отозвать в настройках. Для удаления аккаунта откройте Настройки, Мой профиль, Удалить аккаунт Kelvin Cloud и подтвердите личность. Там же можно удалить локальный профиль. Удаление аккаунта не стирает автоматически независимые записи сети Spyder, историю у сторонних поставщиков, отдельно сохранённые файлы iCloud или экспортированные копии. Управляйте ими в соответствующих сервисах. Резервные копии и служебные журналы могут иметь отдельные сроки хранения."),
            ("Безопасность и выбор", "Kelvin использует меры защиты данных и доступа к аккаунту. Ни одна система хранения или передачи данных не исключает все риски. Можно отказаться от дополнительных сервисов, отозвать системные разрешения или удалить профиль. Уже переданные другому поставщику данные удаляются согласно правилам этого поставщика."),
        ]
        case (.terms, false): return [
            ("Using Kelvin", "These terms apply to Kelvin, including the device-only profile, account services, Vault and optional integrations. By accepting the terms and continuing you agree to use Kelvin in accordance with them. If you do not accept, do not continue."),
            ("Your account", "Use sign-in credentials and devices you are authorized to use. Keep your device, credentials and recovery information secure. You are responsible for actions performed with your account; use the device and session controls if you suspect unauthorized access."),
            ("Your content and permitted use", "You retain your rights to the information you provide. Use Kelvin only for lawful purposes and do not attempt to compromise another account, distribute malicious content or interfere with the service. Only upload or share content that you have permission to use."),
            ("Vault and recovery", "Kelvin is a tool for managing information, not a guarantee against data loss. Maintain independent secure backups of critical information and recovery words. If you lose access to a device or recovery material, some protected data may be unrecoverable. Spyder ID features in Kelvin are identity features, not a financial wallet or investment service."),
            ("Optional third-party services", "Apple, Google, OpenAI, iCloud and the Spyder network are separate services with their own conditions and availability. You choose whether to connect them. AI outputs may contain errors; independently verify important information. Do not rely on generated answers as a substitute for professional advice."),
            ("Availability and updates", "Features may depend on device capabilities, connectivity or external services and may change. Keep your app updated and review new documents when provided. Material changes to the documents should be presented before a new acceptance is requested."),
            ("Ending use", "You may stop using Kelvin, disconnect integrations, sign out or delete your profile from settings. Deleting a profile does not automatically remove information held by independent providers or on a public blockchain."),
            ("Applicable rights", "Nothing in these terms is intended to exclude mandatory consumer or privacy rights. The separate Privacy Policy explains how information is processed."),
        ]
        case (.terms, true): return [
            ("Использование Kelvin", "Эти условия относятся к Kelvin, включая локальный профиль, сервисы аккаунта, Vault и дополнительные интеграции. Принимая условия и продолжая, вы соглашаетесь использовать Kelvin в соответствии с ними. Если вы не согласны, не продолжайте."),
            ("Ваш аккаунт", "Используйте только те учётные данные и устройства, которыми вы имеете право пользоваться. Защищайте устройство, данные входа и восстановления. Вы отвечаете за действия с вашим аккаунтом; при подозрении на несанкционированный доступ используйте управление устройствами и сессиями."),
            ("Ваши данные и допустимое использование", "Вы сохраняете права на предоставленную информацию. Используйте Kelvin только в законных целях. Не пытайтесь получить несанкционированный доступ к чужим аккаунтам, распространять вредоносные материалы или нарушать работу сервиса. Загружайте и передавайте только те материалы, на использование которых у вас есть разрешение."),
            ("Vault и восстановление", "Kelvin — инструмент управления информацией, а не гарантия от потери данных. Создавайте независимые защищённые резервные копии критически важной информации и слов восстановления. При утрате устройства или данных восстановления доступ к части защищённой информации может быть невозможен. Функции Spyder ID в Kelvin относятся к идентификации, а не к финансовому кошельку или инвестиционным услугам."),
            ("Дополнительные сторонние сервисы", "Apple, Google, OpenAI, iCloud и сеть Spyder — отдельные сервисы со своими условиями и доступностью. Вы самостоятельно решаете, подключать ли их. Ответы ИИ могут содержать ошибки; проверяйте важную информацию самостоятельно. Не используйте ответы ИИ вместо профессиональной консультации."),
            ("Доступность и обновления", "Функции могут зависеть от возможностей устройства, подключения к сети и внешних сервисов, а также изменяться. Обновляйте приложение и изучайте новые документы при их появлении. Существенные изменения документов следует представить до запроса нового согласия."),
            ("Прекращение использования", "Вы можете прекратить пользоваться Kelvin, отключить интеграции, выйти из аккаунта или удалить профиль в настройках. Удаление профиля не приводит автоматически к удалению информации у независимых поставщиков или в публичном блокчейне."),
            ("Применимые права", "Эти условия не направлены на ограничение обязательных прав потребителей или прав на защиту персональных данных. Обработка информации описана в отдельной Политике конфиденциальности."),
        ]
        }
    }
}

// A proposed revision is readable but never used to record acceptance until approved and activated.
enum KelvinLegalRevision: String, CaseIterable {
    case bundled, proposed
    var version: String { self == .bundled ? KelvinLegalDocument.version : "1.1" }
    func sections(_ document: KelvinLegalDocument, russian: Bool) -> [(String, String)] {
        let original = document.sections(russian: russian)
        guard self == .proposed else { return original }
        let additions: [(String, String)]
        switch (document, russian) {
        case (.privacy, false): additions = [
            ("Encrypted file synchronization", "If you enable private file synchronization, Kelvin encrypts protected Vault documents and their associated metadata on the device before transferring encrypted records to the private Apple CloudKit database. This requires a Kelvin account and iCloud access. The recovery code is separate from the wallet export password. Pausing synchronization does not erase previously uploaded records. Local deletion is represented by deletion records; it does not guarantee physical removal of every cloud copy."),
            ("Wallet export and import", "Kelvin.pass is an encrypted portable file for protected text records such as passwords, account details, keys and notes. It excludes binary attachments. You choose the file destination and password. The chosen destination may retain a copy. Kelvin does not recover a forgotten archive password. Import preserves matching records and rejects conflicting records rather than silently replacing them."),
            ("Device management", "The account service can store device model, platform, app version and session activity time when available, alongside authentication records. These details support session management. Revoking a session ends its account access, not the local copies of data already held by that device."),
        ]
        case (.privacy, true): additions = [
            ("Зашифрованная синхронизация файлов", "Если включить приватную синхронизацию файлов, Kelvin шифрует защищённые документы Vault и связанные метаданные на устройстве перед передачей зашифрованных записей в личную базу Apple CloudKit. Для этого нужны аккаунт Kelvin и доступ к iCloud. Код восстановления отличается от пароля экспортируемого кошелька. Приостановка синхронизации не стирает ранее загруженные записи. Локальное удаление отражается в записях об удалении; оно не гарантирует физическое удаление всех облачных копий."),
            ("Экспорт и импорт кошелька", "Kelvin.pass — зашифрованный переносимый файл для защищённых текстовых записей, включая пароли, данные аккаунтов, ключи и заметки. Он не содержит бинарных вложений. Вы выбираете место сохранения файла и пароль. Выбранное место хранения может сохранять копию. Kelvin не восстанавливает забытый пароль архива. Импорт сохраняет совпадающие записи и отклоняет конфликтующие вместо их автоматической замены."),
            ("Управление устройствами", "Сервис аккаунтов может хранить модель устройства, платформу, версию приложения и время активности сеанса при наличии этих сведений вместе с записями авторизации. Эти сведения используются для управления сеансами. Отзыв сеанса прекращает его доступ к аккаунту, но не стирает локальные копии данных на устройстве."),
        ]
        case (.terms, false): additions = [
            ("Portable archives and file sync", "Keep independent secure backups and store your archive password and file synchronization recovery code separately. Without them, restoration may be impossible. Exported copies are under your control. Synchronization depends on iCloud and account availability and may stop when conflicting changes are detected. Review errors and preserve local copies before retrying. Ending a session does not remotely erase stored data."),
        ]
        case (.terms, true): additions = [
            ("Переносимые архивы и синхронизация файлов", "Создавайте независимые защищённые резервные копии и храните пароль архива отдельно от кода восстановления синхронизации. Без них восстановление может оказаться невозможным. Экспортированные копии находятся под вашим контролем. Синхронизация зависит от доступности iCloud и аккаунта и может остановиться при конфликтующих изменениях. Проверяйте ошибки и сохраняйте локальные копии перед повторной попыткой. Завершение сеанса не стирает удалённо сохранённые данные."),
        ]
        }
        return original + additions
    }
}

struct KelvinLegalLinks: View {
    var body: some View {
        Section {
            ForEach(KelvinLegalDocument.allCases) { document in
                NavigationLink { KelvinLegalPage(document: document) } label: {
                    KelvinSettingsRow(title: document.title, symbol: document.symbol, color: .gray)
                }
            }
        }
    }
}

struct KelvinLegalPage: View {
    let document: KelvinLegalDocument
    var revision: KelvinLegalRevision = .bundled
    @State private var russian: Bool
    init(document: KelvinLegalDocument, revision: KelvinLegalRevision = .bundled, russian: Bool? = nil) {
        self.document = document
        self.revision = revision
        _russian = State(initialValue: russian ?? (KelvinLanguage.code == "ru"))
    }
    private var documentTitle: String {
        document == .privacy ? (russian ? "Политика конфиденциальности" : "Privacy Policy") : (russian ? "Условия использования" : "Terms of Use")
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Picker(selection: $russian) {
                    Text(verbatim: "English").tag(false)
                    Text(verbatim: "Русский").tag(true)
                } label: { Text(verbatim: russian ? "Язык документа" : "Document language") }
                    .pickerStyle(.segmented)
                Image(systemName: document.symbol).font(.system(size: 36, weight: .light))
                Text(verbatim: documentTitle).font(.largeTitle.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Text(verbatim: (russian ? "Версия " : "Version ") + revision.version).font(.subheadline).foregroundStyle(.secondary)
                if revision == .proposed {
                    Text(verbatim: russian ? "Проект редакции. Не вступил в силу. Дата не установлена." : "Proposed revision. Not in effect. No effective date set.")
                        .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                }
                ForEach(Array(revision.sections(document, russian: russian).enumerated()), id: \.offset) { entry in
                    let section = entry.element
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: section.0).font(.headline)
                        Text(verbatim: section.1).font(.body).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(24).frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity)
                .environment(\.layoutDirection, .leftToRight).textSelection(.enabled)
        }.kelvinSettingsPage(document.title)
    }
}

// MARK: - Portable wallet encryption (separate from provider and iCloud credentials)
enum KelvinPassArchive {
    static let maximumBytes = 32 * 1024 * 1024
    private static let magic = Data("KELVINPASS\u{0}1".utf8)
    private static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        let input = Data(password.utf8)
        guard !input.isEmpty, input.count <= 1024, salt.count == 16 else { throw KelvinError.invalidInput }
        var result = Data(count: 32)
        let count = result.count
        let status: Int32 = result.withUnsafeMutableBytes { output in
            salt.withUnsafeBytes { saltBytes in
                input.withUnsafeBytes { passwordBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.bindMemory(to: Int8.self).baseAddress, input.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000,
                        output.bindMemory(to: UInt8.self).baseAddress, count)
                }
            }
        }
        guard status == kCCSuccess else { throw KelvinError.denied }
        return SymmetricKey(data: result)
    }
    static func seal(_ payload: KelvinWalletPayload, password: String) throws -> Data {
        guard password.count >= 12 else { throw KelvinError.invalidInput }
        let items = try payload.checked()
        let plain = try kelvinCanonical(KelvinWalletPayload(items: items))
        guard plain.count <= maximumBytes - 128 else { throw KelvinError.budgetExceeded }
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { raw in SecRandomCopyBytes(kSecRandomDefault, 16, raw.baseAddress!) }
        guard status == errSecSuccess else { throw KelvinError.denied }
        let header = magic + salt
        guard let encrypted = try AES.GCM.seal(plain, using: key(password, salt: salt), authenticating: header).combined else { throw KelvinError.denied }
        return header + encrypted
    }
    static func open(_ data: Data, password: String) throws -> KelvinWalletPayload {
        let headerSize = magic.count + 16
        guard data.count <= maximumBytes, data.count >= headerSize + 28, data.starts(with: magic) else { throw KelvinError.invalidInput }
        let header = Data(data.prefix(headerSize)), salt = Data(header.suffix(16))
        let encrypted = Data(data.dropFirst(headerSize))
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: key(password, salt: salt), authenticating: header)
        let payload = try JSONDecoder().decode(KelvinWalletPayload.self, from: plain)
        _ = try payload.checked()
        return payload
    }
}

// MARK: - Encrypted private file synchronization
// Existing private CloudKit container and KelvinAttachment record schema are reused.
// The manifest and each independent chunk are authenticated before any local write.
struct KelvinPrivateFileSync: Sendable {
    private let root: Data
    private let account: String
    private let vault: AppleVault
    private static let chunkSize = 8 * 1024 * 1024
    private static let documentLimit = VaultDocument.maximumBytes * 2
    private static let indexLimit = 8 * 1024 * 1024
    init(root: Data, account: String, vault: AppleVault) { self.root = root; self.account = account; self.vault = vault }
    private var key: SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: root), salt: Data(account.utf8), info: Data("kelvin-private-files-v1".utf8), outputByteCount: 32)
    }
    private func indexName(_ workspace: UUID) -> String { "private-index-v1-" + kelvinDigest(Data((account + ":" + workspace.uuidString).utf8)) }
    private func chunkName(_ workspace: UUID, _ id: String, _ ref: KelvinFileRef, _ part: Int) -> String {
        let message = Data("chunk-v1:\(workspace.uuidString):\(id):\(ref.digest):\(ref.parts):\(part)".utf8)
        return "private-part-v1-" + kelvinBase64(Data(HMAC<SHA256>.authenticationCode(for: message, using: key)))
    }
    private func seal(_ data: Data, name: String) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: key, authenticating: Data(name.utf8)).combined else { throw KelvinError.denied }
        return combined
    }
    private func open(_ data: Data, name: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Data(name.utf8))
    }
    private func fetch(_ db: CKDatabase, name: String) async throws -> CKRecord? {
        try Task.checkCancellation()
        do { return try await db.record(for: CKRecord.ID(recordName: name)) }
        catch let error as CKError where error.code == .unknownItem { return nil }
    }
    private func asset(_ record: CKRecord, limit: Int) throws -> Data {
        guard record.recordType == "KelvinAttachment", let file = record["asset"] as? CKAsset, let url = file.fileURL,
              let digest = record["sha256"] as? String else { throw KelvinError.invalidResponse }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= limit else { throw KelvinError.budgetExceeded }
        let data = try KelvinBoundedFile.read(url, expected: size, limit: limit)
        guard data.count == size, kelvinDigest(data) == digest else { throw KelvinError.invalidResponse }
        return data
    }
    private func write(_ data: Data, db: CKDatabase, name: String, existing: CKRecord?) async throws {
        try Task.checkCancellation()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        let record = existing ?? CKRecord(recordType: "KelvinAttachment", recordID: CKRecord.ID(recordName: name))
        record["sha256"] = kelvinDigest(data) as CKRecordValue
        record["asset"] = CKAsset(fileURL: url)
        // save(record) uses the server change tag; a competing index update fails rather than overwriting.
        _ = try await db.save(record)
    }
    private func reference(_ bytes: Data) throws -> KelvinFileRef {
        guard !bytes.isEmpty, bytes.count <= Self.documentLimit else { throw KelvinError.budgetExceeded }
        let ref = KelvinFileRef(digest: kelvinDigest(bytes), parts: (bytes.count + Self.chunkSize - 1) / Self.chunkSize)
        guard ref.valid else { throw KelvinError.budgetExceeded }; return ref
    }
    private func upload(_ bytes: Data, ref: KelvinFileRef, workspace: UUID, id: String, db: CKDatabase, check: @Sendable () async throws -> Void) async throws {
        guard try reference(bytes) == ref else { throw KelvinError.denied }
        for part in 0..<ref.parts {
            try await check()
            let start = part * Self.chunkSize, end = min(bytes.count, start + Self.chunkSize)
            let clear = bytes.subdata(in: start..<end), name = chunkName(workspace, id, ref, part)
            if let existing = try await fetch(db, name: name) {
                try await check()
                let old = try open(asset(existing, limit: Self.chunkSize + 28), name: name)
                guard old == clear else { throw KelvinError.denied }; continue
            }
            try await check()
            do { try await write(seal(clear, name: name), db: db, name: name, existing: nil) }
            catch let error as CKError where error.code == .serverRecordChanged {
                try await check()
                guard let existing = try await fetch(db, name: name), try open(asset(existing, limit: Self.chunkSize + 28), name: name) == clear else { throw KelvinError.denied }
            }
        }
    }
    private func download(ref: KelvinFileRef, workspace: UUID, id: String, db: CKDatabase, check: @Sendable () async throws -> Void) async throws -> VaultDocument {
        var bytes = Data()
        for part in 0..<ref.parts {
            try await check()
            let name = chunkName(workspace, id, ref, part)
            guard let record = try await fetch(db, name: name) else { throw KelvinError.missingRecord }
            try await check()
            let clear = try open(asset(record, limit: Self.chunkSize + 28), name: name)
            guard !clear.isEmpty, clear.count <= Self.chunkSize, bytes.count + clear.count <= Self.documentLimit else { throw KelvinError.invalidResponse }
            bytes.append(clear)
        }
        guard try reference(bytes) == ref else { throw KelvinError.denied }
        let document = try JSONDecoder().decode(VaultDocument.self, from: bytes)
        guard document.workspaceID == workspace, document.id.uuidString == id else { throw KelvinError.denied }
        _ = try VaultDocument(workspace: workspace, title: document.title, mediaType: document.mediaType, bytes: document.bytes, cardTitle: document.cardTitle, caption: document.caption)
        return document
    }
    func verifyRoot(create: Bool, check: @Sendable () async throws -> Void = { try Task.checkCancellation() }) async throws {
        try await check()
        let container = KelvinAttachments.container
        guard try await container.accountStatus() == .available else { throw KelvinError.noCredential }
        try await check()
        let db = container.privateCloudDatabase
        let name = "private-key-v1-" + kelvinDigest(Data(account.utf8))
        let marker = Data("Kelvin private file key v1".utf8)
        if let record = try await fetch(db, name: name) {
            try await check()
            guard try open(asset(record, limit: 1024), name: name) == marker else { throw KelvinError.denied }
        } else {
            try await check()
            guard create else { throw KelvinError.missingRecord }
            try await write(seal(marker, name: name), db: db, name: name, existing: nil)
        }
        try await check()
    }
    func run(workspaces: [UUID], check: @escaping @Sendable () async throws -> Void, changed: @escaping @Sendable () async -> Void = {}) async throws -> Int {
        guard root.count == 32, !workspaces.isEmpty else { throw KelvinError.denied }
        try await check()
        let container = KelvinAttachments.container
        guard try await container.accountStatus() == .available else { throw KelvinError.noCredential }
        let db = container.privateCloudDatabase
        var total = 0
        for workspace in workspaces {
            try await check()
            do {
                let result = try await sync(workspace: workspace, db: db, check: check)
                total += result.count
                if result.changed { await changed() }
            } catch {
                // A failed restore may already have applied authenticated local records.
                await changed()
                throw error
            }
        }
        return total
    }
    private func sync(workspace: UUID, db: CKDatabase, check: @escaping @Sendable () async throws -> Void) async throws -> (count: Int, changed: Bool) {
        let name = indexName(workspace), baseline = try vault.fileSyncBaseline(workspace: workspace)
        let record = try await fetch(db, name: name)
        try await check()
        let remote: KelvinFileIndex
        if let record { remote = try JSONDecoder().decode(KelvinFileIndex.self, from: open(asset(record, limit: Self.indexLimit + 28), name: name)).checked() }
        else { guard baseline == nil else { throw KelvinError.denied }; remote = KelvinFileIndex() }
        var local = KelvinFileIndex()
        local.deleted = try vault.documentDeletions(workspace: workspace)
        // Preserve acknowledged deletions even if the local device lost a deletion marker.
        local.deleted.formUnion(baseline?.deleted ?? [])
        let summaries = try vault.listDocuments(workspace: workspace)
        for summary in summaries where !local.deleted.contains(summary.id.uuidString) {
            try await check()
            let document = try vault.revealDocument(summary.id, workspace: workspace)
            local.files[summary.id.uuidString] = try reference(kelvinCanonical(document))
        }
        let merged = try KelvinFileIndex.merge(local: local, remote: remote, baseline: baseline)
        // Upload immutable chunks before publishing any reference to them.
        for (id, ref) in merged.files where remote.files[id] != ref {
            try await check()
            guard local.files[id] == ref, let uuid = UUID(uuidString: id) else { throw KelvinError.denied }
            let document = try vault.revealDocument(uuid, workspace: workspace)
            try await upload(kelvinCanonical(document), ref: ref, workspace: workspace, id: id, db: db, check: check)
        }
        try await check()
        if record == nil || merged != remote {
            let encoded = try kelvinCanonical(merged)
            guard encoded.count <= Self.indexLimit else { throw KelvinError.budgetExceeded }
            try await write(seal(encoded, name: name), db: db, name: name, existing: record)
        }
        // Restore only authenticated records. An existing document can change category, not bytes.
        var localChanged = false
        for (id, ref) in merged.files where local.files[id] != ref {
            let document = try await download(ref: ref, workspace: workspace, id: id, db: db, check: check)
            try await check()
            if local.files[id] != nil {
                var existing = try vault.revealDocument(document.id, workspace: workspace)
                let oldTitle = existing.title
                let oldCategory = existing.category
                existing.category = document.category
                if oldTitle != document.title {
                    guard KelvinVaultProjection.claims(existing.bytes), document.mediaType == existing.mediaType,
                          try KelvinVaultProjection.filename(document.title) == document.title else { throw KelvinError.denied }
                    _ = try KelvinPassEnvelope.decode(existing.bytes)
                    existing = try existing.renamed(to: document.title)
                }
                guard existing == document, oldCategory == document.category || document.category != nil else { throw KelvinError.denied }
                if oldTitle != document.title { try vault.renameDocument(document.id, workspace: workspace, title: document.title) }
                if oldCategory != document.category {
                    if let category = document.category { try vault.categorizeDocument(document.id, workspace: workspace, category: category) }
                    else { throw KelvinError.denied }
                }
            } else { try vault.addDocument(document) }
            localChanged = true
        }
        // Logical tombstones prevent resurrection. Old encrypted immutable assets remain in iCloud.
        let present = Set(summaries.map { $0.id.uuidString })
        let pendingDeletes = merged.deleted.subtracting(local.deleted).union(merged.deleted.intersection(present))
        for id in pendingDeletes {
            try await check()
            guard let uuid = UUID(uuidString: id) else { throw KelvinError.denied }
            try vault.removeDocument(uuid, workspace: workspace)
            localChanged = true
        }
        try await check()
        try vault.saveFileSyncBaseline(merged, workspace: workspace)
        return (merged.files.count, localChanged)
    }
}
