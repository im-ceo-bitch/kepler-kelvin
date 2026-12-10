"""Portable regression: compile the actual upload method against deterministic CloudKit doubles.
Not an iOS SDK build or a live CloudKit test.
"""
from pathlib import Path
import subprocess, tempfile, unittest
ROOT = Path(__file__).resolve().parents[1]
class UploadRegression(unittest.TestCase):
    def test_upload_control_flow(self):
        source = (ROOT / 'Kelvin/App/KelvinIdentity.swift').read_text()
        start = source.index('    static func upload(_ item: KelvinAttachment, account: String)')
        end = source.index('    static func download(', start)
        method = source[start:end]
        harness = '''import Foundation
struct KelvinAttachment { let sha256: String }
enum KelvinError: Error { case noCredential, invalidResponse, missingRecord }
struct CKError: Error { enum Code { case unknownItem, networkFailure }; let code: Code }
typealias CKRecordValue = String
final class CKAsset { init(fileURL: URL) {} }
final class CKRecord {
    typealias ID = String
    var values: [String: Any] = [:]
    init(recordType: String, recordID: ID) {}
    subscript(key: String) -> Any? { get { values[key] } set { values[key] = newValue } }
}
final class Database {
    var existing: CKRecord?; var failure: CKError?; var saves = 0
    func record(for id: String) async throws -> CKRecord {
        if let failure { throw failure }
        guard let existing else { throw CKError(code: .unknownItem) }; return existing
    }
    func save(_ record: CKRecord) async throws -> CKRecord { saves += 1; existing = record; return record }
}
final class Container {
    enum Status { case available, unavailable }; var status = Status.available
    let privateCloudDatabase = Database()
    func accountStatus() async throws -> Status { status }
}
enum KelvinAttachments {
    static var container = Container(); static var local = true
    static func recordID(_ item: KelvinAttachment, account: String) -> String { account }
    static func path(_ item: KelvinAttachment, account: String) -> URL { URL(fileURLWithPath: "/tmp/fixture") }
    static func exists(_ item: KelvinAttachment, account: String) -> Bool { local }
''' + method + '''}
@main struct Test {
    static func main() async throws {
        let item = KelvinAttachment(sha256: "fixture")
        let c = KelvinAttachments.container; let db = c.privateCloudDatabase
        try await KelvinAttachments.upload(item, account: "a")
        precondition(db.saves == 1 && db.existing?["sha256"] as? String == "fixture")
        try await KelvinAttachments.upload(item, account: "a")
        precondition(db.saves == 1)
        db.existing?["sha256"] = "different"
        do { try await KelvinAttachments.upload(item, account: "a"); fatalError("overwrote conflict") } catch KelvinError.invalidResponse {}
        precondition(db.saves == 1)
        db.failure = CKError(code: .networkFailure)
        do { try await KelvinAttachments.upload(item, account: "a"); fatalError("ignored network error") } catch let e as CKError where e.code == .networkFailure {}
        precondition(db.saves == 1)
        db.failure = nil; db.existing = nil; KelvinAttachments.local = false
        do { try await KelvinAttachments.upload(item, account: "a"); fatalError("missing local file") } catch KelvinError.missingRecord {}
        precondition(db.saves == 1)
        c.status = .unavailable
        do { try await KelvinAttachments.upload(item, account: "a"); fatalError("missing iCloud account") } catch KelvinError.noCredential {}
        precondition(db.saves == 1)
        print("6 iCloud upload regression scenarios passed (CloudKit doubles)")
    }
}
'''
        with tempfile.TemporaryDirectory() as tmp:
            swift = Path(tmp) / 'Upload.swift'; swift.write_text(harness)
            exe = Path(tmp) / 'upload'
            subprocess.run(['swiftc', '-swift-version', '5', '-parse-as-library', str(swift), '-o', str(exe)], check=True, timeout=60)
            subprocess.run([str(exe)], check=True, timeout=10)
if __name__ == '__main__': unittest.main()
