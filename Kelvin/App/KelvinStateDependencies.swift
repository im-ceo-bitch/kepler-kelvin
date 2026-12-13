import Foundation

/// Account-scoped composition root. Factory injection makes storage startup replaceable
/// in tests while preserving the production vault and file layout.
struct KelvinStateDependencies {
    let makeVault: (String) -> AppleVault
    let openStore: (String, AppleVault) async throws -> MemoryStore
    static let live = Self(makeVault: { AppleVault(accountScope: $0) }, openStore: { account, vault in
        try await Task.detached(priority: .userInitiated) {
            let file = KelvinAttachments.accountFolder(account).appendingPathComponent("memory-v1.enc")
            let existing = FileManager.default.fileExists(atPath: file.path) || FileManager.default.fileExists(atPath: file.appendingPathExtension("pre-clean-backup").path)
            let cipher = try vault.memoryCipher(existingStore: existing)
            return try MemoryStore(file: file, cipher: cipher)
        }.value
    })
}
