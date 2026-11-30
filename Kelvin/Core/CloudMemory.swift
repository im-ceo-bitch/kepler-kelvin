import Foundation
import CloudKit

enum CloudMemory {
    static var enabled:Bool {
        #if KELVIN_ICLOUD
        return true
        #else
        return false
        #endif
    }
    struct Snapshot {var data:Data;var date:Date;var tag:String;var user:String}
    private static var container:CKContainer {CKContainer(identifier:"iCloud.com.kepler.kelvin")}
    private static let recordID=CKRecord.ID(recordName:"kelvin-memory-v1")
    static func read() async throws -> Snapshot? {
        guard enabled else{throw DomainError.missing};let user=(try await container.userRecordID()).recordName
        do{let record=try await container.privateCloudDatabase.record(for:recordID);guard let asset=record["archive"] as? CKAsset,let url=asset.fileURL,let tag=record.recordChangeTag,((try url.resourceValues(forKeys:[.fileSizeKey])).fileSize ?? Int.max)<=25_000_000 else{throw DomainError.invalidArchive};let data=try Data(contentsOf:url);let archive=try MemoryPackage.decode(data);try archive.validate();return Snapshot(data:data,date:record.modificationDate ?? Date(),tag:tag,user:user)}catch let error as CKError where error.code == .unknownItem{return nil}
    }
    static func write(data:Data,expectedTag:String?,expectedUser:String?) async throws -> Snapshot {
        guard enabled,data.count<=25_000_000 else{throw DomainError.tooLarge};let user=(try await container.userRecordID()).recordName;let db=container.privateCloudDatabase;let record:CKRecord
        do{record=try await db.record(for:recordID);guard expectedUser==user,expectedTag==record.recordChangeTag else{throw DomainError.locked}}catch let error as CKError where error.code == .unknownItem{guard expectedTag==nil else{throw DomainError.locked};record=CKRecord(recordType:"KelvinMemory",recordID:recordID)}
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer{try? FileManager.default.removeItem(at:temp)};try data.write(to:temp,options:[.atomic,.completeFileProtection]);record["archive"]=CKAsset(fileURL:temp)
        let result=try await db.modifyRecords(saving:[record],deleting:[],savePolicy:.ifServerRecordUnchanged,atomically:true);guard let saved=try result.saveResults[recordID]?.get(),let tag=saved.recordChangeTag else{throw DomainError.invalidResponse};return Snapshot(data:data,date:saved.modificationDate ?? Date(),tag:tag,user:user)
    }
}
