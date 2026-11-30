import Foundation
#if canImport(CloudKit)
import CloudKit

/// Explicit, immutable backups in the user's private iCloud database. Restore imports
/// a new workspace and never overwrites local state. Not continuous sync.
public struct CloudMemoryBackup: Sendable {
    public init() {}
    private var container: CKContainer { CKContainer(identifier: "iCloud.com.kelvin.ac") }
    public func upload(_ data: Data) async throws -> UUID {
        _ = try PortableMemory.decode(data)
        guard data.count <= 25_000_000, try await container.accountStatus() == .available else { throw KelvinError.denied }
        let id = UUID(), url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        let record = CKRecord(recordType: "KelvinMemoryBackup", recordID: .init(recordName: id.uuidString))
        record["archive"] = CKAsset(fileURL: url)
        let saved = try await container.privateCloudDatabase.save(record)
        guard saved.recordID == record.recordID else { throw KelvinError.invalidResponse }; return id
    }
    public func download(_ id: UUID) async throws -> Data {
        guard try await container.accountStatus() == .available else { throw KelvinError.denied }
        let record = try await container.privateCloudDatabase.record(for: .init(recordName: id.uuidString))
        guard record.recordType == "KelvinMemoryBackup", let url = (record["archive"] as? CKAsset)?.fileURL,
              let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 25_000_000 else { throw KelvinError.invalidResponse }
        let data = try Data(contentsOf: url); _ = try PortableMemory.decode(data); return data
    }
    public func delete(_ id: UUID) async throws { let result = try await container.privateCloudDatabase.deleteRecord(withID: .init(recordName:id.uuidString)); guard result.recordName == id.uuidString else { throw KelvinError.invalidResponse } }
}
#endif
