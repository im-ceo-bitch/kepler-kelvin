import SwiftUI
import AuthenticationServices
import CryptoKit
import Security
import UIKit
import CloudKit
import UniformTypeIdentifiers

struct KelvinAccount: Codable, Equatable { let id: String; let email: String?; let provider: String }
struct KelvinSession: Codable, Equatable { let token: String; let account: KelvinAccount; var isLocal: Bool { account.provider == "local" && token.isEmpty } }
private struct KelvinAPIErrorBody: Decodable { let error: String }
private final class KelvinNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
struct KelvinCloudError: LocalizedError { let code: String; let status: Int; var errorDescription: String? { code } }
struct KelvinPreferences: Codable, Equatable {
    // useHistory is a legacy snapshot field; normal chat always has working context.
    // Preserve old stored values for digest/revision compatibility.
    var language: String; var accent: String; var appearance: String; var useMemory: Bool; var useHistory: Bool; var useRelatedHistory: Bool? = nil; var suggestMemory: Bool? = nil
    static var defaults: Self { .init(language: KelvinLanguage.defaultCode, accent: "Black", appearance: "System", useMemory: false, useHistory: true) }
    static func read() -> Self { let d = UserDefaults.standard; return .init(language: KelvinLanguage.code, accent: d.string(forKey: "kelvin.ui.accent") ?? "Black", appearance: d.string(forKey: "kelvin.ui.appearance") ?? "System", useMemory: d.bool(forKey: "kelvin.context.memory"), useHistory: (d.object(forKey: "kelvin.context.history") as? Bool) ?? true, useRelatedHistory: d.bool(forKey: "kelvin.context.relatedHistory"), suggestMemory: d.bool(forKey: "kelvin.context.suggestions")) }
    func apply() { let d = UserDefaults.standard; d.set(language, forKey: KelvinLanguage.preferenceKey); d.set(accent, forKey: "kelvin.ui.accent"); d.set(appearance, forKey: "kelvin.ui.appearance"); d.set(useMemory, forKey: "kelvin.context.memory"); d.set(useHistory, forKey: "kelvin.context.history"); d.set(useRelatedHistory ?? false, forKey: "kelvin.context.relatedHistory"); d.set(suggestMemory ?? false, forKey: "kelvin.context.suggestions") }
}
struct KelvinCloudSnapshot: Codable, Equatable {
    let version: Int; let workspaces: [Workspace]; let records: [MemoryRecord]; let conversations: [Conversation]; let links: [MemoryLink]?; let deletedMemory: [MemoryDeletion]?; let preferences: KelvinPreferences
    init(state: MemoryState, preferences: KelvinPreferences) { version = state.version; workspaces = state.workspaces; records = state.records; conversations = state.conversations; links = state.links; deletedMemory = state.deletedMemory; self.preferences = preferences }
    var state: MemoryState { MemoryState(version: version, workspaces: workspaces, records: records, conversations: conversations, links: links, deletedMemory: deletedMemory) }
}
struct KelvinRemoteSnapshot: Decodable { let revision: String; let snapshot: KelvinCloudSnapshot?; let unchanged: Bool? }
struct KelvinRevision: Decodable { let revision: String }
struct KelvinSyncMarker: Codable { let revision: String; let digest: String }
func kelvinBase64(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
func kelvinDigest(_ data: Data) -> String { kelvinBase64(Data(SHA256.hash(data: data))) }
func kelvinCanonical<T: Encodable>(_ value: T) throws -> Data { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return try e.encode(value) }
private func kelvinRandom() throws -> String { var data = Data(count: 32); let count = data.count; guard data.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }) == errSecSuccess else { throw KelvinError.denied }; return kelvinBase64(data) }

enum KelvinCloudAPI {
    private static let client: URLSession = { let c = URLSessionConfiguration.ephemeral; c.urlCache = nil; c.httpCookieStorage = nil; c.urlCredentialStorage = nil; return URLSession(configuration: c, delegate: KelvinNoRedirect(), delegateQueue: nil) }()
    static let base = URL(string: "https://api.kelvin.ac/v1/identity/")!
    struct Empty: Codable {}
    struct ResultOK: Decodable { let ok: Bool }
    struct Challenge: Decodable { let id: String; let nonce: String }
    struct GoogleStart: Decodable { let url: URL }
    struct GoogleRequest: Encodable { let verifierHash: String }
    struct GoogleExchange: Encodable { let id: String; let code: String; let verifier: String }
    struct AppleExchange: Encodable { let id: String; let token: String }
    struct Upload: Encodable { let revision: String; let snapshot: KelvinCloudSnapshot }
    static func request<R: Decodable>(_ path: String, method: String = "GET", token: String? = nil, data: Data? = nil, revision: String? = nil) async throws -> R {
        var req = URLRequest(url: base.appendingPathComponent(path)); req.httpMethod = method; req.timeoutInterval = 40; req.cachePolicy = .reloadIgnoringLocalCacheData
        if let revision { req.setValue(revision, forHTTPHeaderField: "X-Kelvin-Revision") }
        if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let data { req.httpBody = data; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (bytes, response) = try await client.data(for: req)
        guard let http = response as? HTTPURLResponse, http.url?.host == base.host else { throw KelvinError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else { throw KelvinCloudError(code: (try? JSONDecoder().decode(KelvinAPIErrorBody.self, from: bytes).error) ?? "Kelvin HTTP \(http.statusCode)", status: http.statusCode) }
        return try JSONDecoder().decode(R.self, from: bytes)
    }
    static func post<B: Encodable, R: Decodable>(_ path: String, _ value: B, token: String? = nil) async throws -> R { try await request(path, method: "POST", token: token, data: kelvinCanonical(value)) }
}
enum KelvinSessionStore {
    static let query: [String: Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.kelvin.ac.identity.v1",kSecAttrAccount as String:"session"]
    static func read() -> KelvinSession? { var q = query; q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne; var out: CFTypeRef?; guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data, let s = try? JSONDecoder().decode(KelvinSession.self, from: d), UUID(uuidString: s.account.id) != nil else { return nil }; return s }
    static func save(_ session: KelvinSession) throws { guard UUID(uuidString: session.account.id) != nil else { throw KelvinError.invalidResponse }; let data = try kelvinCanonical(session); let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String:data] as CFDictionary); if status == errSecItemNotFound { var q = query; q[kSecValueData as String] = data; q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly; guard SecItemAdd(q as CFDictionary,nil) == errSecSuccess else { throw KelvinError.denied } } else if status != errSecSuccess { throw KelvinError.denied } }
    static func clear() throws { let result = SecItemDelete(query as CFDictionary); guard result == errSecSuccess || result == errSecItemNotFound else { throw KelvinError.denied } }
}
@MainActor final class KelvinIdentity: ObservableObject {
    @Published private(set) var session: KelvinSession?
    @Published var working = false
    @Published var error = ""
    @Published var importLocal = false
    private let browser = KelvinIdentityBrowser()
    init() { if let existing = KelvinSessionStore.read() { activate(existing) } }
    private func activate(_ value: KelvinSession) { UserDefaults.standard.set(value.account.id, forKey: "kelvin.identity.scope"); let data = UserDefaults.standard.data(forKey: "kelvin.preferences." + value.account.id); (data.flatMap { try? JSONDecoder().decode(KelvinPreferences.self, from: $0) } ?? .defaults).apply(); PassSIWCAccount.shared.resetForKelvinIdentity(); session = value }
    private func accept(_ value: KelvinSession) throws { try KelvinSessionStore.save(value); if importLocal { UserDefaults.standard.set(true, forKey: "kelvin.import." + value.account.id) }; activate(value) }
    func startLocal() {
        guard session == nil, !working else { return }
        do {
            // Keep the same local scope if the user returns to this device-only profile.
            let key = "kelvin.identity.local.id"
            let stored = UserDefaults.standard.string(forKey: key).flatMap { UUID(uuidString: $0) }
            let id = (stored ?? UUID()).uuidString.lowercased()
            UserDefaults.standard.set(id, forKey: key)
            try accept(KelvinSession(token: "", account: KelvinAccount(id: id, email: nil, provider: "local")))
        } catch { self.error = error.localizedDescription }
    }
    func acceptSpyder(_ value: KelvinSession) throws { guard session == nil else { throw KelvinError.denied }; try accept(value) }
    func google() async { guard !working else { return }; working = true; error = ""; defer { working = false }; do { let verifier = try kelvinRandom(); let start: KelvinCloudAPI.GoogleStart = try await KelvinCloudAPI.post("google/start", KelvinCloudAPI.GoogleRequest(verifierHash: kelvinDigest(Data(verifier.utf8)))); guard start.url.scheme == "https", start.url.host == "accounts.google.com" else { throw KelvinError.denied }; let url = try await browser.google(start.url); let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []; guard let id = q.first(where: {$0.name == "id"})?.value, let code = q.first(where: {$0.name == "code"})?.value else { throw KelvinError.denied }; let value: KelvinSession = try await KelvinCloudAPI.post("google/exchange", KelvinCloudAPI.GoogleExchange(id: id, code: code, verifier: verifier)); try accept(value) } catch { self.error = error.localizedDescription } }
    func apple() async { guard !working else { return }; working = true; error = ""; defer { working = false }; do { let c: KelvinCloudAPI.Challenge = try await KelvinCloudAPI.post("apple/challenge", KelvinCloudAPI.Empty()); let token = try await browser.apple(nonce: c.nonce); let value: KelvinSession = try await KelvinCloudAPI.post("apple", KelvinCloudAPI.AppleExchange(id: c.id, token: token)); try accept(value) } catch { self.error = error.localizedDescription } }
    func logout() async { guard let session, !working else { return }; working = true; defer { working = false }; do { if !session.isLocal { let _: KelvinCloudAPI.ResultOK = try await KelvinCloudAPI.post("logout", KelvinCloudAPI.Empty(), token: session.token) } } catch let e as KelvinCloudError where e.status == 401 {} catch { self.error = error.localizedDescription; return }; do { try KelvinSessionStore.clear(); UserDefaults.standard.removeObject(forKey: "kelvin.identity.scope"); PassSIWCAccount.shared.resetForKelvinIdentity(); self.session = nil } catch { self.error = error.localizedDescription } }
    func deleteCloudAccount() async -> Bool {
        guard let current = session, !current.isLocal, !working else { return false }
        working = true; error = ""; defer { working = false }
        do {
            try await AppleVault.authorizeManagement()
            let result: KelvinCloudAPI.ResultOK = try await KelvinCloudAPI.post("account/delete", ["confirmation": "DELETE_KELVIN_ACCOUNT"], token: current.token)
            guard result.ok else { throw KelvinError.invalidResponse }
        } catch let failure as KelvinCloudError where failure.code == "FRESH_SIGN_IN_REQUIRED" {
            error = "Sign out and sign in again before deleting this account."; return false
        } catch { self.error = error.localizedDescription; return false }
        // Account deletion has committed remotely. Never upload local data again with this account.
        let account = current.account.id
        var cleanupFailed = false
        do { try KelvinSessionStore.clear() } catch { cleanupFailed = true }
        PassSIWCAccount.shared.resetForKelvinIdentity()
        for service in ["com.kelvin.ac.vault.v1." + account, "com.kelvin.ac.siwc.v1." + account] {
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
            let result = SecItemDelete(query as CFDictionary)
            if result != errSecSuccess && result != errSecItemNotFound { cleanupFailed = true }
        }
        let folder = KelvinAttachments.accountFolder(account)
        if FileManager.default.fileExists(atPath: folder.path) {
            do { try FileManager.default.removeItem(at: folder) } catch { cleanupFailed = true }
        }
        let defaults = UserDefaults.standard
        for key in ["kelvin.sync.", "kelvin.preferences.", "kelvin.import.", "kelvin.forma.collection."] { defaults.removeObject(forKey: key + account) }
        defaults.removeObject(forKey: "kelvin.identity.scope")
        PassSIWCAccount.shared.resetForKelvinIdentity()
        importLocal = false; session = nil
        error = cleanupFailed ? "Kelvin Cloud account deleted. Some local data could not be removed; contact support." : "Kelvin Cloud account deleted. Independent iCloud files and Spyder ID are unchanged."
        return true
    }
    func expired() { do { try KelvinSessionStore.clear(); UserDefaults.standard.removeObject(forKey: "kelvin.identity.scope"); PassSIWCAccount.shared.resetForKelvinIdentity(); session = nil; error = "Session expired. Sign in to restore Kelvin." } catch { self.error = error.localizedDescription } }
}
@MainActor private final class KelvinIdentityBrowser: NSObject, ASWebAuthenticationPresentationContextProviding, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private var web: ASWebAuthenticationSession?
    private var controller: ASAuthorizationController?
    private var appleContinuation: CheckedContinuation<String, Error>?
    private func window() -> UIWindow? { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow) }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { window() ?? ASPresentationAnchor() }
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { window() ?? ASPresentationAnchor() }
    func google(_ url: URL) async throws -> URL { try await withCheckedThrowingContinuation { continuation in let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "kelvin-identity") { url, error in if let url, url.scheme == "kelvin-identity", url.host == "oauth" { continuation.resume(returning: url) } else { continuation.resume(throwing: error ?? KelvinError.denied) } }; web = session; session.presentationContextProvider = self; session.prefersEphemeralWebBrowserSession = true; if !session.start() { continuation.resume(throwing: KelvinError.denied) } } }
    func apple(nonce: String) async throws -> String { try await withCheckedThrowingContinuation { continuation in appleContinuation = continuation; let request = ASAuthorizationAppleIDProvider().createRequest(); request.requestedScopes = [.email]; request.nonce = nonce; let c = ASAuthorizationController(authorizationRequests: [request]); controller = c; c.delegate = self; c.presentationContextProvider = self; c.performRequests() } }
    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) { let c = appleContinuation; appleContinuation = nil; self.controller = nil; guard let value = authorization.credential as? ASAuthorizationAppleIDCredential, let data = value.identityToken, let token = String(data: data, encoding: .utf8) else { c?.resume(throwing: KelvinError.invalidResponse); return }; c?.resume(returning: token) }
    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) { let c = appleContinuation; appleContinuation = nil; self.controller = nil; c?.resume(throwing: error) }
}
@MainActor struct KelvinIdentityGate: View {
    @StateObject private var identity = KelvinIdentity()
    @State private var spyderSheet = false
    @State private var showAccountOptions = false
    @Environment(\.scenePhase) private var phase
    @State private var authorizedAccount: String?
    @State private var authorizing = false
    @State private var attempt = UUID()
    @State private var unlockFailed = false
    var body: some View {
        Group {
            if let session = identity.session {
                if authorizedAccount == session.account.id || !UserDefaults.standard.bool(forKey: "kelvin.vault.faceID." + session.account.id) {
                    KelvinInterfaceHost(session: session, identity: identity).id(session.account.id)
                        .onAppear { if !UserDefaults.standard.bool(forKey: "kelvin.vault.faceID." + session.account.id) { authorizedAccount = session.account.id; try? FileManager.default.removeItem(at: FileManager.default.temporaryDirectory.appendingPathComponent("KelvinPassPreview", isDirectory: true)) } }
                        .overlay { if phase != .active { KelvinDesign.background.ignoresSafeArea().overlay { KelvinWordmark(width: 120) } } }
                } else {
                    VStack(spacing: 18) {
                        KelvinWordmark(width: 145)
                        Image(systemName: "faceid").font(.system(size: 42, weight: .light))
                        Text("Unlock Kelvin Pass").font(.title2.weight(.semibold))
                        if authorizing { ProgressView() }
                        else { KelvinPrimaryButton(title: "Unlock") { unlock() } }
                        if unlockFailed { Text("Authentication was not completed.").font(.footnote).foregroundStyle(.secondary) }
                    }.padding(30).frame(maxWidth: .infinity, maxHeight: .infinity).background(KelvinDesign.background)
                    .onAppear { unlock() }
                }
            } else {
                loginContent.sheet(isPresented: $spyderSheet) { KelvinSpyderSheet(identity: identity, linking: false) }
            }
        }
        .onChange(of: phase) { _, value in
            if value == .background { if let id = identity.session?.account.id, UserDefaults.standard.bool(forKey: "kelvin.vault.faceID." + id) { authorizedAccount = nil }; attempt = UUID(); authorizing = false; unlockFailed = false; KelvinMarkdownCache.shared.clear() }
            if value == .active && !unlockFailed { unlock() }
        }
        .onChange(of: identity.session?.account.id) { _, _ in authorizedAccount = nil; attempt = UUID(); authorizing = false; unlockFailed = false; unlock() }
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
                try await AppleVault.authorizeManagement()
                guard attempt == token, identity.session?.account.id == id, phase != .background else { return }
                authorizedAccount = id
            } catch { if attempt == token { unlockFailed = true } }
        }
    }
    private var loginContent: some View {
        VStack(spacing: 18) {
            Spacer(); KelvinWordmark().frame(maxWidth: 220)
            Text("Your intelligence. Everywhere.").foregroundStyle(.secondary)
            Spacer()
            KelvinPrimaryButton(title: "Start using Kelvin Pass") { identity.startLocal() }
            Text("No account or internet required. Your Vault stays on this device.").font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(showAccountOptions ? "Hide existing account options" : "Already have a Kelvin account?") { withAnimation { showAccountOptions.toggle() } }.font(.footnote)
            if showAccountOptions {
            Button { spyderSheet = true } label: {
                HStack { Image(systemName: "fingerprint"); Text("Continue with Spyder ID").fontWeight(.semibold) }
                    .frame(maxWidth: .infinity).padding(16).foregroundStyle(.white).background(.black, in: Capsule())
            }.buttonStyle(.plain)
            Button { Task { await identity.google() } } label: {
                HStack { Text("G").font(.headline); Text("Continue with Google").fontWeight(.semibold) }
                    .frame(maxWidth: .infinity).padding(16).background(.regularMaterial, in: Capsule()).overlay { Capsule().strokeBorder(.secondary.opacity(0.25)) }
            }.buttonStyle(.plain)
            Button { Task { await identity.apple() } } label: {
                HStack { Image(systemName: "apple.logo"); Text("Continue with Apple").fontWeight(.semibold) }
                    .foregroundStyle(.white).frame(maxWidth: .infinity).padding(16).background(.black, in: Capsule())
            }.buttonStyle(.plain)
            if identity.working { ProgressView() }
            if !identity.error.isEmpty { Text(identity.error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            if FileManager.default.fileExists(atPath: KelvinAttachments.legacyMemory.path) { Toggle("Import existing local chats into this account", isOn: $identity.importLocal).font(.footnote) }
            Text("Existing accounts retain their original sync settings. A local profile does not sync or transfer data between devices.").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }.padding(24).disabled(identity.working)
    }
}

enum KelvinAttachments {
    static var base: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Kelvin", isDirectory: true) }
    static var legacyMemory: URL { base.appendingPathComponent("memory-v1.enc") }
    static func accountFolder(_ account: String) -> URL { base.appendingPathComponent("Accounts", isDirectory: true).appendingPathComponent(account, isDirectory: true) }
    static func path(_ item: KelvinAttachment, account: String) -> URL { accountFolder(account).appendingPathComponent("Attachments", isDirectory: true).appendingPathComponent(item.id.uuidString) }
    static func exists(_ item: KelvinAttachment, account: String) -> Bool { FileManager.default.fileExists(atPath: path(item, account: account).path) }
    static func importFile(_ url: URL, account: String) throws -> KelvinAttachment { let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }; let values = try url.resourceValues(forKeys: [.fileSizeKey,.isRegularFileKey,.contentTypeKey]); guard values.isRegularFile == true, let size = values.fileSize, size <= 100 * 1024 * 1024 else { throw KelvinError.invalidInput }; let data = try Data(contentsOf: url, options: .mappedIfSafe); guard data.count == size else { throw KelvinError.invalidInput }; let item = KelvinAttachment(name: url.lastPathComponent, byteCount: size, type: values.contentType?.identifier ?? "public.data", sha256: kelvinDigest(data)); try write(data, item: item, account: account); return item }
    static func write(_ data: Data, item: KelvinAttachment, account: String) throws { guard data.count == item.byteCount, kelvinDigest(data) == item.sha256 else { throw KelvinError.invalidResponse }; let url = path(item, account: account); var folder = url.deletingLastPathComponent(); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); var values = URLResourceValues(); values.isExcludedFromBackup = true; try folder.setResourceValues(values); try data.write(to: url, options: [.atomic,.completeFileProtection]) }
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
    static func download(_ item: KelvinAttachment, account: String) async throws { guard try await container.accountStatus() == .available else { throw KelvinError.noCredential }; let record = try await container.privateCloudDatabase.record(for: recordID(item, account: account)); guard record["sha256"] as? String == item.sha256, let asset = record["asset"] as? CKAsset, let url = asset.fileURL else { throw KelvinError.invalidResponse }; try write(Data(contentsOf: url, options: .mappedIfSafe), item: item, account: account) }
}
@MainActor struct KelvinAttachmentRow: View {
    let item: KelvinAttachment; let account: String
    @State private var working = false; @State private var notice = ""; @State private var available = false; @State private var shareURL: URL?
    var body: some View { VStack(alignment: .leading, spacing: 8) { HStack { Image(systemName: "doc").font(.title2); VStack(alignment: .leading) { Text(item.name).lineLimit(2); Text(ByteCountFormatter.string(fromByteCount: Int64(item.byteCount), countStyle: .file)).font(.caption).foregroundStyle(.secondary) }; Spacer(); if working { ProgressView() } }; if available { Button("Save to iCloud", systemImage: "icloud.and.arrow.up") { run(upload: true) }; if let shareURL { ShareLink(item: shareURL) { Label("Open / export file", systemImage: "square.and.arrow.up") } } else { Button("Prepare file for export", systemImage: "square.and.arrow.up") { do { let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); let target = folder.appendingPathComponent(URL(fileURLWithPath: item.name).lastPathComponent); try FileManager.default.copyItem(at: KelvinAttachments.path(item, account: account), to: target); shareURL = target } catch { notice = error.localizedDescription } } } } else { Button("Download from iCloud", systemImage: "icloud.and.arrow.down") { run(upload: false) } }; if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.secondary) } }.padding(12).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18)).disabled(working).onAppear { available = KelvinAttachments.exists(item, account: account) }.onDisappear { if let shareURL { try? FileManager.default.removeItem(at: shareURL.deletingLastPathComponent()); self.shareURL = nil } } }
    private func run(upload: Bool) { working = true; notice = ""; Task { defer { working = false }; do { if upload { try await KelvinAttachments.upload(item, account: account); notice = "Saved to iCloud" } else { try await KelvinAttachments.download(item, account: account); available = true; notice = "Downloaded" } } catch { notice = error.localizedDescription } } }
}

// Vault transport is isolated from ordinary Kelvin Cloud snapshots and every model client.
struct KelvinVaultRemote: Decodable { let revision: Int; let ciphertext: String? }
struct KelvinVaultUpload: Encodable { let revision: Int; let ciphertext: String }
struct KelvinVaultRevision: Decodable { let revision: Int }
struct KelvinVaultDeviceKey: Codable {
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
