#if canImport(Security) && canImport(CryptoKit)
import Foundation
import Security
import CryptoKit
import LocalAuthentication
public final class AppleVault: @unchecked Sendable {
    private let service: String
    private let accountScope: String?
    private let lock = NSLock()
    public init(accountScope: String? = nil) { self.accountScope = accountScope; self.service = "com.kelvin.ac.vault.v1" + (accountScope.map { "." + $0 } ?? "") }
    private func query(_ account: String) -> [String: Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:account,kSecAttrSynchronizable as String:false] }
    private func read(_ account: String) throws -> Data { var q = query(account); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne; var out: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary,&out); if status == errSecItemNotFound {throw KelvinError.noCredential}; guard status == errSecSuccess, let data = out as? Data else {throw KelvinError.denied}; return data }
    private func save(_ bytes: Data, account: String) throws { let q = query(account); let status = SecItemUpdate(q as CFDictionary,[kSecValueData as String:bytes,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as CFDictionary); if status == errSecItemNotFound {var add = q; add[kSecValueData as String] = bytes; add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly; guard SecItemAdd(add as CFDictionary,nil) == errSecSuccess else {throw KelvinError.denied}} else if status != errSecSuccess {throw KelvinError.denied} }
    /// Enumerate only provider/service secret entries; never expose memory encryption keys.
    public func protectedValues() async throws -> [String] { try readProtectedValues() }
    private func readProtectedValues() throws -> [String] {
        lock.lock(); defer { lock.unlock() }
        let q: [String: Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:service, kSecAttrSynchronizable as String:false, kSecMatchLimit as String:kSecMatchLimitAll, kSecReturnAttributes as String:true, kSecReturnData as String:true]
        var result: CFTypeRef?; let code = SecItemCopyMatching(q as CFDictionary, &result)
        if code == errSecItemNotFound { return [] }
        guard code == errSecSuccess, let rows = result as? [[String: Any]] else { throw KelvinError.denied }
        return try rows.flatMap { row -> [String] in
            guard let account = row[kSecAttrAccount as String] as? String else { throw KelvinError.denied }
            guard account.hasPrefix("provider/") || account.hasPrefix("service/") else { return [] }
            guard let data = row[kSecValueData as String] as? Data, let text = String(data: data, encoding: .utf8) else { throw KelvinError.denied }
            if account.hasPrefix("service/vault-item/") { return try JSONDecoder().decode(VaultItem.self,from:data).protectedValues }
            return [text]
        }
    }
    public static func authorizeManagement(reason: String = "Authorize Kelvin Vault management", cancelTitle: String = "Cancel") async throws {
        try Task.checkCancellation()
        let context = LAContext(); context.localizedCancelTitle = cancelTitle
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        var error: NSError?; guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { throw KelvinError.denied }
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else { throw KelvinError.denied }
        try Task.checkCancellation()
    }
    private func itemAccount(_ id:UUID,workspace:UUID) -> String { "service/vault-item/\(workspace)/\(id)" }
    private func decodeItem(_ id:UUID,workspace:UUID) throws -> VaultItem {
        guard !(try isDeleted(.init(workspaceID: workspace, id: id))) else { throw KelvinError.noCredential }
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
            try Task.checkCancellation()
            guard let name = row[kSecAttrAccount as String] as? String, name.hasPrefix(prefix) else { return nil }
            guard let id = UUID(uuidString:String(name.dropFirst(prefix.count))) else { throw KelvinError.denied }; if try isDeleted(.init(workspaceID: workspace, id: id)) { return nil }; return try decodeItem(id,workspace:workspace).summary
        }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    /// Exact selected records, read under one lock. No provider keys, tombstones or other workspaces.
    func selectedItems(_ ids: Set<UUID>, workspace: UUID) throws -> [VaultItem] {
        guard !ids.isEmpty, ids.count <= 50_000 else { throw KelvinError.invalidInput }
        lock.lock(); defer { lock.unlock() }
        return try ids.sorted { $0.uuidString < $1.uuidString }.map { try decodeItem($0, workspace: workspace) }
    }
    public func addItem(_ item:VaultItem) throws {
        lock.lock(); defer { lock.unlock() }
        guard !(try isDeleted(item.cloudID)) else { throw KelvinError.denied }
        try save(JSONEncoder().encode(item),account:itemAccount(item.id,workspace:item.workspaceID))
    }
    // Used only before the first cloud sync when the initial transcript transaction failed.
    func discardUncommittedItem(_ id: UUID, workspace: UUID) throws {
        lock.lock(); defer { lock.unlock() }; try deleteRecord(.init(workspaceID: workspace, id: id))
    }
    func summary(_ id: UUID, workspace: UUID) throws -> VaultItemSummary {
        lock.lock(); defer { lock.unlock() }; return try decodeItem(id, workspace: workspace).summary
    }
    func updateMetadata(_ id: UUID, workspace: UUID, title: String, service: String, project: String, purpose: String) throws -> VaultItemSummary {
        lock.lock(); defer { lock.unlock() }
        var item = try decodeItem(id, workspace: workspace)
        item.title = title; item.serviceName = service; item.projectName = project; item.purpose = purpose
        item.metadataRevision = (item.metadataRevision ?? 0) + 1
        _ = try VaultCloudSnapshot(items: [item], deleted: []).validated()
        try save(JSONEncoder().encode(item), account: itemAccount(id, workspace: workspace)); return item.summary
    }
    public func revealItem(_ id:UUID,workspace:UUID) throws -> String {
        lock.lock(); defer { lock.unlock() }; var item = try decodeItem(id,workspace:workspace); item.lastRevealedAt = Date(); try save(JSONEncoder().encode(item),account:itemAccount(id,workspace:workspace)); return item.secret
    }
    public func revealField(_ id: UUID, field: UUID, workspace: UUID) throws -> String {
        lock.lock(); defer { lock.unlock() }
        let item = try decodeItem(id, workspace: workspace)
        if let fields = item.fields { guard let value = fields.first(where: { $0.id == field })?.value else { throw KelvinError.denied }; return value }
        guard id == field else { throw KelvinError.denied }; return item.secret
    }
    public func removeItem(_ id:UUID,workspace:UUID) throws {
        lock.lock(); defer { lock.unlock() }; try markDeleted(.init(workspaceID: workspace, id: id)); try deleteRecord(.init(workspaceID: workspace, id: id))
    }
    // Tombstones are local Keychain entries; a failed cleanup never resurrects a deleted card.
    private func tombstoneAccount(_ id: VaultCloudID) -> String { "vault-cloud/deleted/" + id.sortKey }
    private func isDeleted(_ id: VaultCloudID) throws -> Bool {
        do { _ = try read(tombstoneAccount(id)); return true } catch KelvinError.noCredential { return false }
    }
    private func markDeleted(_ id: VaultCloudID) throws { try save(Data([1]), account: tombstoneAccount(id)) }
    private func deleteRecord(_ id: VaultCloudID) throws {
        let status = SecItemDelete(query(itemAccount(id.id, workspace: id.workspaceID)) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KelvinError.denied }
    }
    private func cloudSnapshotUnlocked() throws -> VaultCloudSnapshot {
        let q: [String: Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrSynchronizable as String:false,kSecMatchLimit as String:kSecMatchLimitAll,kSecReturnAttributes as String:true]
        var result: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return .init(items: [], deleted: []) }
        guard status == errSecSuccess, let rows = result as? [[String: Any]] else { throw KelvinError.denied }
        var ids: [VaultCloudID] = [], deleted: [VaultCloudID] = []
        for row in rows {
            guard let account = row[kSecAttrAccount as String] as? String else { throw KelvinError.denied }
            let tomb = account.hasPrefix("vault-cloud/deleted/")
            guard tomb || account.hasPrefix("service/vault-item/") else { continue }
            let parts = account.split(separator: "/")
            guard parts.count == 4, let workspace = UUID(uuidString: String(parts[2])), let id = UUID(uuidString: String(parts[3])) else { throw KelvinError.denied }
            let key = VaultCloudID(workspaceID: workspace, id: id)
            if tomb { deleted.append(key) } else { ids.append(key) }
        }
        let tombstones = Set(deleted)
        let items = try ids.filter { !tombstones.contains($0) }.map { try decodeItem($0.id, workspace: $0.workspaceID) }
        return try VaultCloudSnapshot(items: items, deleted: deleted).validated()
    }
    public func cloudSnapshot() throws -> VaultCloudSnapshot {
        lock.lock(); defer { lock.unlock() }; return try cloudSnapshotUnlocked()
    }
    // Called only after local decryption, validation and merge. Replaying is safe after interruption.
    public func applyCloudSnapshot(_ snapshot: VaultCloudSnapshot) throws {
        lock.lock(); defer { lock.unlock() }
        let local = try cloudSnapshotUnlocked()
        let merged = try local.merged(with: snapshot)
        guard merged == snapshot else { throw KelvinError.denied }
        let existing = Dictionary(uniqueKeysWithValues: local.items.map { ($0.cloudID, $0) }), previousDeletes = Set(local.deleted)
        for item in merged.items where existing[item.cloudID] != item { try save(JSONEncoder().encode(item), account: itemAccount(item.id, workspace: item.workspaceID)) }
        for id in merged.deleted where !previousDeletes.contains(id) { try markDeleted(id) }
        for id in merged.deleted { try deleteRecord(id) }
    }
    #if canImport(KelvinPassKit)
    /// Additive transfer only. Pre-encode every record; never overwrite an existing Keychain row.
    /// Roll back rows inserted by this attempt on a reported write failure. Process termination
    /// can interrupt a batch; replaying the same archive is safe and never changes existing rows.
    func applyPortableImport(_ plan: KelvinNativeTransfer.Plan) throws {
        lock.lock(); defer { lock.unlock() }
        let local = try cloudSnapshotUnlocked()
        try KelvinNativeTransfer.insertAdditions(plan, current: local, insert: { id, bytes in
            var q = query(itemAccount(id.id, workspace: id.workspaceID)); q[kSecValueData as String] = bytes
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw KelvinError.denied }
        }, rollback: { id in try deleteRecord(id) })
    }
    #endif
    // An account-scoped, hardware-bound envelope holds the recovery root and revision marker.
    func cloudKeyData() throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        do { return try read("vault-cloud/key-v1") } catch KelvinError.noCredential { return nil }
    }
    func saveCloudKeyData(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }; try save(data, account: "vault-cloud/key-v1")
    }
    // Dedicated encrypted document directory; cloud transfer uses a separate recovery key.
    func privateFileSyncKey() throws -> Data? {
        lock.lock(); defer { lock.unlock() }
        do { return try read("private-file-sync/key-v1") } catch KelvinError.noCredential { return nil }
    }
    func savePrivateFileSyncKey(_ key: Data) throws {
        guard key.count == 32 else { throw KelvinError.invalidInput }
        lock.lock(); defer { lock.unlock() }; try save(key, account: "private-file-sync/key-v1")
    }
    // Store the potentially large index as an encrypted, atomic file rather than a Keychain value.
    private func fileSyncIndexCipher(workspace: UUID) throws -> (SymmetricKey, Data) {
        let root = try read("private-file-sync/key-v1")
        guard root.count == 32 else { throw KelvinError.denied }
        let context = Data(("kelvin-file-index-local-v1:" + (accountScope ?? "legacy") + ":" + workspace.uuidString).utf8)
        let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: root), salt: context, info: Data("local-index".utf8), outputByteCount: 32)
        return (key, context)
    }
    func fileSyncBaseline(workspace: UUID) throws -> KelvinFileIndex? {
        lock.lock(); defer { lock.unlock() }
        let url = try documentDirectory(workspace).appendingPathComponent(".kelvin-file-index-v1")
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 28, size <= 8 * 1024 * 1024 + 28 else { throw KelvinError.invalidInput }
        let (key, context) = try fileSyncIndexCipher(workspace: workspace)
        let data = try Data(contentsOf: url)
        guard data.count == size else { throw KelvinError.invalidInput }
        let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: context)
        return try JSONDecoder().decode(KelvinFileIndex.self, from: clear).checked()
    }
    func saveFileSyncBaseline(_ index: KelvinFileIndex, workspace: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        let url = try documentDirectory(workspace).appendingPathComponent(".kelvin-file-index-v1")
        let (key, context) = try fileSyncIndexCipher(workspace: workspace)
        let clear = try JSONEncoder().encode(index.checked())
        guard clear.count <= 8 * 1024 * 1024,
              let encrypted = try AES.GCM.seal(clear, using: key, authenticating: context).combined else { throw KelvinError.budgetExceeded }
        #if os(iOS) || os(tvOS) || os(watchOS)
        try encrypted.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try encrypted.write(to: url, options: [.atomic])
        #endif
    }
    private func documentDeletionName(_ id: UUID, workspace: UUID) -> String { "private-file-sync/deleted/" + workspace.uuidString + "/" + id.uuidString }
    func documentDeletions(workspace: UUID) throws -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        let prefix = "private-file-sync/deleted/" + workspace.uuidString + "/"
        let q: [String: Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrSynchronizable as String:false,kSecMatchLimit as String:kSecMatchLimitAll,kSecReturnAttributes as String:true]
        var result: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let rows = result as? [[String: Any]] else { throw KelvinError.denied }
        return Set(rows.compactMap { row in
            guard let name = row[kSecAttrAccount as String] as? String, name.hasPrefix(prefix) else { return nil }
            return String(name.dropFirst(prefix.count))
        })
    }

    private func documentDirectory(_ workspace: UUID) throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var folder = base.appendingPathComponent(accountScope.map { "Kelvin/Accounts/\($0)/PrivateDocuments/" } ?? "Kelvin/PrivateDocuments/", isDirectory: true).appendingPathComponent(workspace.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true; try folder.setResourceValues(values)
        return folder
    }
    private func documentCipher(_ workspace: UUID, create: Bool) throws -> AppleCipher {
        let name = "identity/document-key/" + workspace.uuidString
        do { let bytes = try read(name); guard bytes.count == 32 else { throw KelvinError.denied }; return AppleCipher(key: SymmetricKey(data: bytes)) }
        catch KelvinError.noCredential { guard create else { throw KelvinError.noCredential }; let key = SymmetricKey(size: .bits256); try save(key.withUnsafeBytes { Data($0) }, account: name); return AppleCipher(key: key) }
    }
    private func decodeDocument(_ url: URL, workspace: UUID, cipher: AppleCipher, maximumBytes: Int = VaultDocument.maximumBytes) throws -> VaultDocument {
        try Task.checkCancellation()
        guard maximumBytes > 0, maximumBytes <= VaultDocument.maximumBytes else { throw KelvinError.invalidInput }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        // Bound the encrypted JSON envelope before decrypting; previews use a
        // smaller cap than an explicit file open, even if a summary is stale.
        guard size > 0, size <= maximumBytes * 2 else { throw KelvinError.invalidInput }
        let encrypted = try Data(contentsOf: url)
        guard encrypted.count == size else { throw KelvinError.invalidInput }
        try Task.checkCancellation()
        let document = try JSONDecoder().decode(VaultDocument.self, from: cipher.open(encrypted))
        try Task.checkCancellation()
        guard document.workspaceID == workspace, document.id.uuidString == url.deletingPathExtension().lastPathComponent, !document.bytes.isEmpty, document.bytes.count <= maximumBytes else { throw KelvinError.denied }
        return document
    }
    private func summaryURL(_ url: URL) -> URL { url.deletingPathExtension().appendingPathExtension("kvmeta") }
    private func writeSummary(_ summary: VaultDocumentSummary, url: URL, cipher: AppleCipher) throws {
        let data = try cipher.seal(JSONEncoder().encode(summary))
        #if os(iOS) || os(tvOS) || os(watchOS)
        try data.write(to: summaryURL(url), options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: summaryURL(url), options: [.atomic])
        #endif
    }
    private func readSummary(_ url: URL, workspace: UUID, cipher: AppleCipher, decoded: VaultDocumentSummary? = nil) throws -> VaultDocumentSummary {
        try Task.checkCancellation()
        let metadataURL = summaryURL(url)
        if let size = try? metadataURL.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size > 0, size <= 128 * 1024,
           let data = try? Data(contentsOf: metadataURL), data.count == size,
           let summary = try? JSONDecoder().decode(VaultDocumentSummary.self, from: cipher.open(data)),
           summary.id.uuidString == url.deletingPathExtension().lastPathComponent,
           (1...VaultDocument.maximumBytes).contains(summary.byteCount) { return summary }
        // The encrypted original is authoritative; corrupt/missing sidecars are
        // rebuilt only after a validated read, never deleted from storage.
        let summary = try decoded ?? decodeDocument(url, workspace: workspace, cipher: cipher).summary
        try Task.checkCancellation()
        try? writeSummary(summary, url: url, cipher: cipher)
        return summary
    }
    // A batch is committed only when its encrypted intent marker is removed. Recovery
    // rolls back an interrupted, unacknowledged batch before exposing any documents.
    private struct DocumentBatch: Codable { let workspace: UUID; let ids: [UUID] }
    private func batchMarker(_ folder: URL) -> URL { folder.appendingPathComponent(".kelvin-document-batch-v1") }
    private func documentURL(_ id: UUID, folder: URL) -> URL { folder.appendingPathComponent(id.uuidString).appendingPathExtension("kvdoc") }
    private func writeProtected(_ bytes: Data, to url: URL) throws {
        #if os(iOS) || os(tvOS) || os(watchOS)
        try bytes.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try bytes.write(to: url, options: [.atomic])
        #endif
    }
    private func removeIfPresent(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError { }
    }
    private func recoverDocumentBatch(_ folder: URL, workspace: UUID) throws {
        let marker = batchMarker(folder)
        guard FileManager.default.fileExists(atPath: marker.path) else { return }
        let cipher = try documentCipher(workspace, create: false)
        let size = try marker.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= 16 * 1024 else { throw KelvinError.denied }
        let batch = try JSONDecoder().decode(DocumentBatch.self, from: cipher.open(Data(contentsOf: marker)))
        guard batch.workspace == workspace, !batch.ids.isEmpty, batch.ids.count <= 10, Set(batch.ids).count == batch.ids.count else { throw KelvinError.denied }
        for id in batch.ids {
            let url = documentURL(id, folder: folder)
            try removeIfPresent(url); try removeIfPresent(summaryURL(url))
        }
        try removeIfPresent(marker)
    }
    private func documentIsDeleted(_ id: UUID, workspace: UUID) throws -> Bool {
        do { _ = try read(documentDeletionName(id, workspace: workspace)); return true }
        catch KelvinError.noCredential { return false }
    }
    private func activeDocumentURL(_ id: UUID, workspace: UUID) throws -> URL {
        let folder = try documentDirectory(workspace)
        try recoverDocumentBatch(folder, workspace: workspace)
        guard !(try documentIsDeleted(id, workspace: workspace)) else { throw KelvinError.missingRecord }
        let url = documentURL(id, folder: folder)
        guard FileManager.default.fileExists(atPath: url.path) else { throw KelvinError.missingRecord }
        return url
    }
    // The encrypted body is authoritative. Invalidate the derived cache before committing
    // changes, so interruption cannot leave a valid but outdated cache after the write.
    private func replaceDocument(_ document: VaultDocument, url: URL, cipher: AppleCipher) throws {
        let data = try cipher.seal(JSONEncoder().encode(document))
        try removeIfPresent(summaryURL(url))
        try writeProtected(data, to: url)
        try? writeSummary(document.summary, url: url, cipher: cipher)
    }
    func categorizeDocument(_ id: UUID, workspace: UUID, category: VaultDocumentCategory) throws {
        lock.lock(); defer { lock.unlock() }
        let url = try activeDocumentURL(id, workspace: workspace)
        let cipher = try documentCipher(workspace, create: false)
        var document = try decodeDocument(url, workspace: workspace, cipher: cipher)
        // Upgrade legacy sidecar-only categories before invalidating the cache.
        let previous = try readSummary(url, workspace: workspace, cipher: cipher).category
        if document.category != previous {
            document.category = previous
            try writeProtected(cipher.seal(JSONEncoder().encode(document)), to: url)
        }
        document.category = category
        try replaceDocument(document, url: url, cipher: cipher)
    }
    /// Atomic replacement of only the filename. Preserve identity and bytes for private-file sync.
    func renameDocument(_ id: UUID, workspace: UUID, title: String) throws {
        lock.lock(); defer { lock.unlock() }
        let url = try activeDocumentURL(id, workspace: workspace)
        let cipher = try documentCipher(workspace, create: false)
        var document = try decodeDocument(url, workspace: workspace, cipher: cipher)
        let previous = try readSummary(url, workspace: workspace, cipher: cipher).category
        if document.category != previous {
            document.category = previous
            try writeProtected(cipher.seal(JSONEncoder().encode(document)), to: url)
        }
        document = try document.renamed(to: title)
        try replaceDocument(document, url: url, cipher: cipher)
    }
    public func addDocument(_ document: VaultDocument) throws { try addDocuments([document]) }
    public func addDocuments(_ documents: [VaultDocument]) throws {
        guard let workspace = documents.first?.workspaceID, !documents.isEmpty, documents.count <= 10,
              documents.allSatisfy({ $0.workspaceID == workspace }), Set(documents.map(\.id)).count == documents.count else { throw KelvinError.invalidInput }
        lock.lock(); defer { lock.unlock() }
        let folder = try documentDirectory(workspace)
        try recoverDocumentBatch(folder, workspace: workspace)
        let existing = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "kvdoc" }
        let cipher = try documentCipher(workspace, create: existing.isEmpty)
        // Preflight the entire batch before publishing the intent. Never roll back a pre-existing row.
        for document in documents {
            guard !(try documentIsDeleted(document.id, workspace: workspace)) else { throw KelvinError.denied }
            let url = documentURL(document.id, folder: folder)
            guard !FileManager.default.fileExists(atPath: url.path) else { throw KelvinError.invalidInput }
            try removeIfPresent(summaryURL(url))
        }
        let marker = batchMarker(folder)
        let intent = DocumentBatch(workspace: workspace, ids: documents.map(\.id))
        try writeProtected(cipher.seal(JSONEncoder().encode(intent)), to: marker)
        do {
            for document in documents {
                let url = documentURL(document.id, folder: folder)
                try writeProtected(cipher.seal(JSONEncoder().encode(document)), to: url)
                try? writeSummary(document.summary, url: url, cipher: cipher)
            }
            try removeIfPresent(marker)
        } catch {
            // Keep the marker if rollback itself fails; next access must retry recovery.
            try recoverDocumentBatch(folder, workspace: workspace)
            throw error
        }
    }
    public func listDocuments(workspace: UUID) throws -> [VaultDocumentSummary] {
        lock.lock(); defer { lock.unlock() }
        let folder = try documentDirectory(workspace)
        try recoverDocumentBatch(folder, workspace: workspace)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "kvdoc" }
        guard !files.isEmpty else { return [] }; let cipher = try documentCipher(workspace, create: false)
        return try files.compactMap { url -> VaultDocumentSummary? in
            try Task.checkCancellation()
            guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { throw KelvinError.denied }
            if try documentIsDeleted(id, workspace: workspace) { return nil }
            #if canImport(ObjectiveC)
            // A legacy document may need JSON/base64 reconstruction; release
            // transient Foundation allocations after each individual file.
            return try autoreleasepool { try readSummary(url, workspace: workspace, cipher: cipher) }
            #else
            return try readSummary(url, workspace: workspace, cipher: cipher)
            #endif
        }.sorted { $0.createdAt > $1.createdAt }
    }
    public func revealDocument(_ id: UUID, workspace: UUID, maximumBytes: Int = VaultDocument.maximumBytes) throws -> VaultDocument {
        try Task.checkCancellation()
        lock.lock(); defer { lock.unlock() }
        try Task.checkCancellation()
        let url = try activeDocumentURL(id, workspace: workspace)
        let cipher = try documentCipher(workspace, create: false)
        var document = try decodeDocument(url, workspace: workspace, cipher: cipher, maximumBytes: maximumBytes)
        let previous = try readSummary(url, workspace: workspace, cipher: cipher, decoded: document.summary)
        document.category = previous.category
        if document.imageGeometry == nil, document.mediaType.hasPrefix("image/") {
            document.imageGeometry = previous.imageGeometry ?? VaultImageGeometry.read(document.bytes)
        }
        if let geometry = document.imageGeometry, geometry != previous.imageGeometry {
            try? writeSummary(document.summary, url: url, cipher: cipher)
        }
        return document
    }
    public func removeDocument(_ id: UUID, workspace: UUID, markForSync: Bool = true) throws {
        lock.lock(); defer { lock.unlock() }
        let folder = try documentDirectory(workspace)
        try recoverDocumentBatch(folder, workspace: workspace)
        let url = documentURL(id, folder: folder)
        if markForSync { try save(Data([1]), account: documentDeletionName(id, workspace: workspace)) }
        try removeIfPresent(url)
        try removeIfPresent(summaryURL(url))
    }
    public func memoryCipher(existingStore: Bool) throws -> AppleCipher {lock.lock(); defer{lock.unlock()}; let name = "memory-encryption-key"; do {let data = try read(name); guard data.count == 32 else {throw KelvinError.denied}; return AppleCipher(key:SymmetricKey(data:data))} catch KelvinError.noCredential {guard !existingStore else {throw KelvinError.denied}; let key = SymmetricKey(size:.bits256); try save(key.withUnsafeBytes{Data($0)},account:name); return AppleCipher(key:key)} }
}
public struct AppleCipher: DataCipher { private let key: SymmetricKey; fileprivate init(key: SymmetricKey){self.key=key}; public func seal(_ data: Data) throws -> Data {guard let bytes = try AES.GCM.seal(data,using:key).combined else {throw KelvinError.denied}; return bytes}; public func open(_ data: Data) throws -> Data {try AES.GCM.open(AES.GCM.SealedBox(combined:data),using:key)} }
#endif
