#if canImport(CloudKit) && canImport(CryptoKit) && (os(iOS) || os(macOS))
import Foundation
import CloudKit
import CryptoKit

/// Apple-only adapter. Application supplies existing container and a separately managed 256-bit key.
/// Key distribution/recovery is deliberately outside this component. Never pass Vault credentials.
@available(iOS 17.0, macOS 14.0, *)
public actor AppleCloudTransport: MemorySnapshotTransport {
    private let container: CKContainer
    private let key: SymmetricKey
    private let expectedAppleUser: String
    public init(containerIdentifier: String, keyData: Data, expectedAppleUser: String) throws {
        guard keyData.count == 32, !expectedAppleUser.isEmpty else {throw MemoryError.invalid}
        self.container=CKContainer(identifier:containerIdentifier); self.key=SymmetricKey(data:keyData); self.expectedAppleUser=expectedAppleUser
    }
    private func checkAccount() async throws {
        let user = try await container.userRecordID()
        guard user.recordName == expectedAppleUser else {throw MemoryError.scope}
    }
    private func name(_ scope: MemoryScope) -> String {
        "kelvin-understanding-v1-" + scope.account.uuidString + "-" + (scope.workspace?.uuidString ?? "personal")
    }
    public func read(scope: MemoryScope) async throws -> RemoteMemorySnapshot? {
        try await checkAccount()
        let id=CKRecord.ID(recordName:name(scope))
        do {
            let record=try await container.privateCloudDatabase.record(for:id)
            guard let asset=record["ciphertext"] as? CKAsset, let url=asset.fileURL, let tag=record.recordChangeTag,
                  ((try url.resourceValues(forKeys:[.fileSizeKey])).fileSize ?? Int.max) <= 33*1024*1024 else {throw MemoryError.invalid}
            let data=try Data(contentsOf:url)
            let box=try AES.GCM.SealedBox(combined:data)
            let clear=try AES.GCM.open(box,using:key,authenticating:Data(name(scope).utf8))
            try await checkAccount()
            return RemoteMemorySnapshot(bytes:clear,version:tag)
        } catch let e as CKError where e.code == .unknownItem {return nil}
    }
    public func write(scope: MemoryScope, bytes: Data, expectedVersion: String?) async throws -> String {
        guard bytes.count <= 32*1024*1024 else {throw MemoryError.oversized}
        try await checkAccount()
        let id=CKRecord.ID(recordName:name(scope)), db=container.privateCloudDatabase
        // Isolate the throwing lookup from the version check. A version conflict
        // must never enter the missing-record creation path.
        let existing: CKRecord?
        do {
            existing = try await db.record(for: id)
        } catch let error as CKError where error.code == .unknownItem {
            existing = nil
        }
        let record: CKRecord
        if let existing {
            guard let expectedVersion, existing.recordChangeTag == expectedVersion else {
                throw SnapshotSyncError.conflict
            }
            record = existing
        } else {
            guard expectedVersion == nil else {throw SnapshotSyncError.conflict}
            record = CKRecord(recordType: "KelvinUnderstanding", recordID: id)
        }
        guard let sealed=try AES.GCM.seal(bytes,using:key,authenticating:Data(name(scope).utf8)).combined else {throw MemoryError.invalid}
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {try? FileManager.default.removeItem(at:url)}
        try sealed.write(to:url,options:.atomic)
        record["ciphertext"]=CKAsset(fileURL:url)
        try await checkAccount()
        let results=try await db.modifyRecords(saving:[record],deleting:[],savePolicy:.ifServerRecordUnchanged,atomically:true)
        guard let saved=try results.saveResults[id]?.get(),let tag=saved.recordChangeTag else {throw MemoryError.invalid}
        return tag
    }
}
#endif
