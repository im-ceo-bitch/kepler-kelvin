#if canImport(Security) && canImport(CryptoKit)
import Foundation
import Security
import CryptoKit
import LocalAuthentication
public final class AppleVault: CredentialBroker, @unchecked Sendable {
    private let service = "com.kelvin.ac.vault.v1"
    private let lock = NSLock()
    public init() {}
    private func query(_ account: String) -> [String: Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:account,kSecAttrSynchronizable as String:false] }
    private func read(_ account: String) throws -> Data { var q = query(account); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne; var out: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary,&out); if status == errSecItemNotFound {throw KelvinError.noCredential}; guard status == errSecSuccess, let data = out as? Data else {throw KelvinError.denied}; return data }
    private func save(_ bytes: Data, account: String) throws { let q = query(account); let status = SecItemUpdate(q as CFDictionary,[kSecValueData as String:bytes] as CFDictionary); if status == errSecItemNotFound {var add = q; add[kSecValueData as String] = bytes; add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly; guard SecItemAdd(add as CFDictionary,nil) == errSecSuccess else {throw KelvinError.denied}} else if status != errSecSuccess {throw KelvinError.denied} }
    private func account(_ ref: CredentialRef) -> String { "provider/\(ref.workspace.uuidString)/\(ref.provider.rawValue)" + (ref.endpoint.map { "/" + SHA256.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() } ?? "") }
    public func set(_ secret: String, ref: CredentialRef) throws { guard !secret.isEmpty, secret.utf8.count <= 8192, !secret.contains("\n"), !secret.contains("\r") else {throw KelvinError.invalidInput}; lock.lock(); defer{lock.unlock()}; try save(Data(secret.utf8),account:account(ref)) }
    public func remove(_ ref: CredentialRef) throws { lock.lock(); defer{lock.unlock()}; let result = SecItemDelete(query(account(ref)) as CFDictionary); guard result == errSecSuccess || result == errSecItemNotFound else {throw KelvinError.denied} }
    /// Enumerate only provider/service secret entries; never expose memory encryption keys.
    public func protectedValues() async throws -> [String] { try readProtectedValues() }
    private func readProtectedValues() throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        let q: [String: Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service, kSecAttrSynchronizable as String:false, kSecMatchLimit as String:kSecMatchLimitAll, kSecReturnAttributes as String:true, kSecReturnData as String:true]
        var result: CFTypeRef?; let code = SecItemCopyMatching(q as CFDictionary, &result)
        if code == errSecItemNotFound { return [] }
        guard code == errSecSuccess, let rows = result as? [[String: Any]] else { throw KelvinError.denied }
        return try rows.compactMap { row in
            guard let account = row[kSecAttrAccount as String] as? String else { throw KelvinError.denied }
            guard account.hasPrefix("provider/") || account.hasPrefix("service/") else { return nil }
            guard let data = row[kSecValueData as String] as? Data, let text = String(data: data, encoding: .utf8) else { throw KelvinError.denied }
            if account.hasPrefix("service/vault-item/") { return try JSONDecoder().decode(VaultItem.self,from:data).secret }
            return text
        }
    }
    public static func authorizeManagement() async throws {
        let context = LAContext(); context.localizedCancelTitle = "Cancel"
        var error: NSError?; guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { throw KelvinError.denied }
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: (UserDefaults.standard.string(forKey: "kelvin.ui.language") ?? (Locale.preferredLanguages.first?.hasPrefix("ru") == true ? "ru" : "en")) == "ru" ? "Подтверди управление сейфом Kelvin" : "Authorize Kelvin Vault management") else { throw KelvinError.denied }
    }
    public func credential(_ ref: CredentialRef) async throws -> String { try readCredential(ref) }
    private func readCredential(_ ref: CredentialRef) throws -> String {lock.lock(); defer{lock.unlock()}; guard let s = String(data:try read(account(ref)),encoding:.utf8) else {throw KelvinError.denied}; return s}
    private func itemAccount(_ id:UUID,workspace:UUID) -> String { "service/vault-item/\(workspace)/\(id)" }
    private func decodeItem(_ id:UUID,workspace:UUID) throws -> VaultItem {
        let item = try JSONDecoder().decode(VaultItem.self,from:read(itemAccount(id,workspace:workspace)))
        guard item.workspaceID == workspace, item.id == id else { throw KelvinError.denied }; return item
    }
    public func listItems(workspace:UUID) throws -> [VaultItemSummary] {
        lock.lock(); defer { lock.unlock() }
        let q: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrSynchronizable as String:false,kSecMatchLimit as String:kSecMatchLimitAll,kSecReturnAttributes as String:true]
        var result: CFTypeRef?; let code = SecItemCopyMatching(q as CFDictionary,&result)
        if code == errSecItemNotFound { return [] }; guard code == errSecSuccess, let rows = result as? [[String:Any]] else { throw KelvinError.denied }
        let prefix = "service/vault-item/\(workspace)/"
        return try rows.compactMap { row -> VaultItemSummary? in
            guard let name = row[kSecAttrAccount as String] as? String, name.hasPrefix(prefix) else { return nil }
            guard let id = UUID(uuidString:String(name.dropFirst(prefix.count))) else { throw KelvinError.denied }; return try decodeItem(id,workspace:workspace).summary
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    public func addItem(_ item:VaultItem) throws {
        lock.lock(); defer { lock.unlock() }
        try save(JSONEncoder().encode(item),account:itemAccount(item.id,workspace:item.workspaceID))
    }
    public func revealItem(_ id:UUID,workspace:UUID) throws -> String {
        lock.lock(); defer { lock.unlock() }; var item = try decodeItem(id,workspace:workspace); item.lastRevealedAt = Date(); try save(JSONEncoder().encode(item),account:itemAccount(id,workspace:workspace)); return item.secret
    }
    public func removeItem(_ id:UUID,workspace:UUID) throws {
        lock.lock(); defer { lock.unlock() }; let status = SecItemDelete(query(itemAccount(id,workspace:workspace)) as CFDictionary); guard status == errSecSuccess || status == errSecItemNotFound else { throw KelvinError.denied }
    }
    private func telegramAccount(_ w: UUID) -> String { "service/telegram/" + w.uuidString }
    public func setTelegramToken(_ token: String, workspace: UUID) throws { guard TelegramBotClient.validToken(token) else { throw KelvinError.invalidInput }; lock.lock(); defer { lock.unlock() }; try save(Data(token.utf8),account:telegramAccount(workspace)) }
    public func telegramToken(workspace: UUID) throws -> String { lock.lock(); defer { lock.unlock() }; guard let token = String(data:try read(telegramAccount(workspace)),encoding:.utf8), TelegramBotClient.validToken(token) else { throw KelvinError.denied }; return token }
    public func removeTelegramToken(workspace: UUID) throws { lock.lock(); defer { lock.unlock() }; let status = SecItemDelete(query(telegramAccount(workspace)) as CFDictionary); guard status == errSecSuccess || status == errSecItemNotFound else { throw KelvinError.denied } }
    private func voiceAccount(_ workspace: UUID) -> String { "service/expressive-voice/" + workspace.uuidString }
    public func setVoiceToken(_ token: String, workspace: UUID) throws {
        guard !token.isEmpty, token.utf8.count <= 8192, !token.contains("\n"), !token.contains("\r") else { throw KelvinError.invalidInput }
        lock.lock(); defer { lock.unlock() }; try save(Data(token.utf8), account: voiceAccount(workspace))
    }
    public func voiceToken(workspace: UUID) throws -> String {
        lock.lock(); defer { lock.unlock() }; guard let result = String(data: try read(voiceAccount(workspace)), encoding: .utf8) else { throw KelvinError.denied }; return result
    }
    public func removeVoiceToken(workspace: UUID) throws {
        lock.lock(); defer { lock.unlock() }; let status = SecItemDelete(query(voiceAccount(workspace)) as CFDictionary); guard status == errSecSuccess || status == errSecItemNotFound else { throw KelvinError.denied }
    }
    public func setGitHubToken(_ token:String,workspace:UUID) throws { guard !token.isEmpty, token.utf8.count <= 8192, !token.contains("\n"), !token.contains("\r") else { throw KelvinError.invalidInput }; lock.lock(); defer { lock.unlock() }; try save(Data(token.utf8),account:"service/github/\(workspace)") }
    public func githubToken(workspace:UUID) throws -> String { lock.lock(); defer { lock.unlock() }; guard let token = String(data:try read("service/github/\(workspace)"),encoding:.utf8) else { throw KelvinError.denied }; return token }
    public func removeGitHubToken(workspace:UUID) throws { lock.lock(); defer { lock.unlock() }; let code = SecItemDelete(query("service/github/\(workspace)") as CFDictionary); guard code == errSecSuccess || code == errSecItemNotFound else { throw KelvinError.denied } }
    public func setMacPair(_ token:String,workspace:UUID) throws { guard token.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil else { throw KelvinError.invalidInput }; lock.lock(); defer { lock.unlock() }; try save(Data(token.utf8),account:"service/mac-runtime/\(workspace)") }
    public func macPair(workspace:UUID) throws -> String { lock.lock(); defer { lock.unlock() }; guard let token=String(data:try read("service/mac-runtime/\(workspace)"),encoding:.utf8) else { throw KelvinError.denied }; return token }
    public func removeMacPair(workspace:UUID) throws { lock.lock(); defer { lock.unlock() }; let code=SecItemDelete(query("service/mac-runtime/\(workspace)") as CFDictionary); guard code == errSecSuccess || code == errSecItemNotFound else { throw KelvinError.denied } }
    private func cloudAccountName(workspace:UUID, origin:String) throws -> String { _ = try AccountClient.origin(origin); return "service/cloudflare/\(workspace)/" + SHA256.hash(data:Data(origin.utf8)).map{String(format:"%02x",$0)}.joined() }
    public func setCloudSession(_ token:String,workspace:UUID,origin:String) throws { guard token.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil else { throw KelvinError.invalidInput }; let name = try cloudAccountName(workspace:workspace,origin:origin); lock.lock(); defer { lock.unlock() }; try save(Data(token.utf8),account:name) }
    public func cloudSession(workspace:UUID,origin:String) throws -> String { let name = try cloudAccountName(workspace:workspace,origin:origin); lock.lock(); defer { lock.unlock() }; guard let s = String(data:try read(name),encoding:.utf8) else { throw KelvinError.denied }; return s }
    public func removeCloudSession(workspace:UUID,origin:String) throws { let name = try cloudAccountName(workspace:workspace,origin:origin); lock.lock(); defer { lock.unlock() }; let code = SecItemDelete(query(name) as CFDictionary); guard code == errSecSuccess || code == errSecItemNotFound else { throw KelvinError.denied } }
    private func agentAccount(workspace:UUID,origin:String) throws -> String { let url = try GatewayContract.endpoint(origin); return "service/openclaw/\(workspace)/" + SHA256.hash(data:Data(url.absoluteString.utf8)).map{String(format:"%02x",$0)}.joined() }
    public func setAgentToken(_ token:String,workspace:UUID,origin:String) throws { guard !token.isEmpty, token.utf8.count <= 8192, !token.contains("|"), !token.contains("\n"), !token.contains("\r") else { throw KelvinError.invalidInput }; let name = try agentAccount(workspace:workspace,origin:origin); lock.lock(); defer{lock.unlock()}; try save(Data(token.utf8),account:name) }
    public func agentToken(workspace:UUID,origin:String) throws -> String { let name = try agentAccount(workspace:workspace,origin:origin); lock.lock(); defer{lock.unlock()}; guard let value = String(data:try read(name),encoding:.utf8) else { throw KelvinError.denied }; return value }
    public func removeAgentToken(workspace:UUID,origin:String) throws { let name = try agentAccount(workspace:workspace,origin:origin); lock.lock(); defer{lock.unlock()}; let code = SecItemDelete(query(name) as CFDictionary); guard code == errSecSuccess || code == errSecItemNotFound else { throw KelvinError.denied } }
    public func gatewayIdentity(workspace: UUID, origin: String) throws -> Data {
        _ = try GatewayContract.endpoint(origin); lock.lock(); defer { lock.unlock() }
        let name = "identity/gateway/\(workspace)/" + SHA256.hash(data:Data(origin.utf8)).map{String(format:"%02x",$0)}.joined()
        do { let bytes = try read(name); guard bytes.count == 32 else { throw KelvinError.denied }; return bytes } catch KelvinError.noCredential { let bytes = Curve25519.Signing.PrivateKey().rawRepresentation; try save(bytes,account:name); return bytes }
    }
    // Dedicated encrypted document directory. No iCloud copies, no document text in the model broker.
    private func documentDirectory(_ workspace: UUID) throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var folder = base.appendingPathComponent("Kelvin/PrivateDocuments/", isDirectory: true).appendingPathComponent(workspace.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true; try folder.setResourceValues(values)
        return folder
    }
    private func documentCipher(_ workspace: UUID, create: Bool) throws -> AppleCipher {
        let name = "identity/document-key/" + workspace.uuidString
        do { let bytes = try read(name); guard bytes.count == 32 else { throw KelvinError.denied }; return AppleCipher(key: SymmetricKey(data: bytes)) }
        catch KelvinError.noCredential { guard create else { throw KelvinError.noCredential }; let key = SymmetricKey(size: .bits256); try save(key.withUnsafeBytes { Data($0) }, account: name); return AppleCipher(key: key) }
    }
    private func decodeDocument(_ url: URL, workspace: UUID, cipher: AppleCipher) throws -> VaultDocument {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= VaultDocument.maximumBytes * 2 else { throw KelvinError.invalidInput }
        let document = try JSONDecoder().decode(VaultDocument.self, from: cipher.open(Data(contentsOf: url)))
        guard document.workspaceID == workspace, document.id.uuidString == url.deletingPathExtension().lastPathComponent, document.bytes.count <= VaultDocument.maximumBytes else { throw KelvinError.denied }
        return document
    }
    public func addDocument(_ document: VaultDocument) throws {
        lock.lock(); defer { lock.unlock() }
        let folder = try documentDirectory(document.workspaceID)
        let existing = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "kvdoc" }
        guard existing.count < 50 else { throw KelvinError.budgetExceeded }
        let cipher = try documentCipher(document.workspaceID, create: existing.isEmpty)
        let url = folder.appendingPathComponent(document.id.uuidString).appendingPathExtension("kvdoc")
        let encrypted = try cipher.seal(JSONEncoder().encode(document))
        #if os(iOS) || os(tvOS) || os(watchOS)
        try encrypted.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try encrypted.write(to: url, options: [.atomic])
        #endif
    }
    public func listDocuments(workspace: UUID) throws -> [VaultDocumentSummary] {
        lock.lock(); defer { lock.unlock() }
        let folder = try documentDirectory(workspace)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "kvdoc" }
        guard !files.isEmpty else { return [] }; let cipher = try documentCipher(workspace, create: false)
        return try files.map { try decodeDocument($0, workspace: workspace, cipher: cipher).summary }.sorted { $0.createdAt > $1.createdAt }
    }
    public func revealDocument(_ id: UUID, workspace: UUID) throws -> VaultDocument {
        lock.lock(); defer { lock.unlock() }
        let url = try documentDirectory(workspace).appendingPathComponent(id.uuidString).appendingPathExtension("kvdoc")
        return try decodeDocument(url, workspace: workspace, cipher: documentCipher(workspace, create: false))
    }
    public func removeDocument(_ id: UUID, workspace: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        let url = try documentDirectory(workspace).appendingPathComponent(id.uuidString).appendingPathExtension("kvdoc")
        try FileManager.default.removeItem(at: url)
    }
    public func hasCredential(_ ref: CredentialRef) -> Bool {
        lock.lock(); defer { lock.unlock() }
        var q = query(account(ref)); q[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess
    }
    public func memoryCipher(existingStore: Bool) throws -> AppleCipher {lock.lock(); defer{lock.unlock()}; let name = "memory-encryption-key"; do {let data = try read(name); guard data.count == 32 else {throw KelvinError.denied}; return AppleCipher(key:SymmetricKey(data:data))} catch KelvinError.noCredential {guard !existingStore else {throw KelvinError.denied}; let key = SymmetricKey(size:.bits256); try save(key.withUnsafeBytes{Data($0)},account:name); return AppleCipher(key:key)} }
}
public struct AppleCipher: DataCipher { private let key: SymmetricKey; fileprivate init(key: SymmetricKey){self.key=key}; public func seal(_ data: Data) throws -> Data {guard let bytes = try AES.GCM.seal(data,using:key).combined else {throw KelvinError.denied}; return bytes}; public func open(_ data: Data) throws -> Data {try AES.GCM.open(AES.GCM.SealedBox(combined:data),using:key)} }
#endif
