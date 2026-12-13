import Foundation
import KelvinPassKit
#if canImport(CryptoKit) && canImport(CommonCrypto) && canImport(Security)
import CryptoKit
import CommonCrypto
import Security
#elseif os(Linux)
// OpenSSL implementation of the Apple API shapes used by the extracted source.
// This validates the actual archive and sync logic, not Apple SDK linking or Keychain behavior.
@_silgen_name("kid_rand") private func kidRand(_ out: UnsafeMutablePointer<UInt8>?, _ n: Int32) -> Int32
@_silgen_name("kid_pbkdf") private func kidPBKDF(_ p: UnsafePointer<Int8>?, _ pn: Int32, _ s: UnsafePointer<UInt8>?, _ sn: Int32, _ r: Int32, _ out: UnsafeMutablePointer<UInt8>?, _ n: Int32) -> Int32
@_silgen_name("kid_sha") private func kidSHA(_ p: UnsafePointer<UInt8>?, _ n: Int32, _ out: UnsafeMutablePointer<UInt8>?)
@_silgen_name("kid_hmac") private func kidHMAC(_ k: UnsafePointer<UInt8>?, _ kn: Int32, _ p: UnsafePointer<UInt8>?, _ pn: Int32, _ out: UnsafeMutablePointer<UInt8>?)
@_silgen_name("kid_gcm") private func kidGCM(_ enc: Int32, _ key: UnsafePointer<UInt8>?, _ nonce: UnsafePointer<UInt8>?, _ aad: UnsafePointer<UInt8>?, _ an: Int32, _ input: UnsafePointer<UInt8>?, _ n: Int32, _ output: UnsafeMutablePointer<UInt8>?, _ tag: UnsafeMutablePointer<UInt8>?) -> Int32
let kCCPBKDF2: UInt32 = 2, kCCPRFHmacAlgSHA256: UInt32 = 3
let kCCSuccess: Int32 = 0, errSecSuccess: Int32 = 0, kSecRandomDefault = 0
typealias CCPBKDFAlgorithm = UInt32
typealias CCPseudoRandomAlgorithm = UInt32
func CCKeyDerivationPBKDF(_ alg: UInt32,_ p: UnsafePointer<Int8>?,_ pn: Int,_ s: UnsafePointer<UInt8>?,_ sn: Int,_ prf: UInt32,_ rounds: UInt32,_ out: UnsafeMutablePointer<UInt8>?,_ n: Int)->Int32 {
    guard alg == kCCPBKDF2, prf == kCCPRFHmacAlgSHA256 else { return -1 }
    return kidPBKDF(p,Int32(pn),s,Int32(sn),Int32(rounds),out,Int32(n))
}
func SecRandomCopyBytes(_ rng: Int,_ n: Int,_ out: UnsafeMutableRawPointer) -> Int32 { kidRand(out.assumingMemoryBound(to: UInt8.self),Int32(n)) }
struct SymmetricKey { let bytes: Data; init(data: Data) { bytes = data } }
enum SHA256 {
    static func hash(data: Data) -> Data { var out = [UInt8](repeating:0,count:32); let a = Array(data); kidSHA(a,Int32(a.count),&out); return Data(out) }
}
enum HMAC<H> {
    static func authenticationCode(for data: Data, using key: SymmetricKey) -> Data { var out = [UInt8](repeating:0,count:32); let k = Array(key.bytes), a = Array(data); kidHMAC(k,Int32(k.count),a,Int32(a.count),&out); return Data(out) }
}
enum HKDF<H> {
    static func deriveKey(inputKeyMaterial: SymmetricKey,salt: Data,info: Data,outputByteCount: Int) -> SymmetricKey {
        precondition(outputByteCount == 32)
        let prk = HMAC<H>.authenticationCode(for: inputKeyMaterial.bytes, using: SymmetricKey(data: salt))
        return SymmetricKey(data: HMAC<H>.authenticationCode(for: info + Data([1]), using: SymmetricKey(data: prk)))
    }
}
enum AES { enum GCM {
    struct SealedBox { let combined: Data?; init(combined: Data) throws { guard combined.count >= 28 else { throw KelvinError.denied }; self.combined = combined } }
    static func seal(_ clear: Data, using key: SymmetricKey, authenticating aad: Data) throws -> SealedBox {
        var nonce = [UInt8](repeating:0,count:12), tag = [UInt8](repeating:0,count:16), output = [UInt8](repeating:0,count:clear.count+16)
        guard kidRand(&nonce,12) == 0, kidGCM(1,Array(key.bytes),nonce,Array(aad),Int32(aad.count),Array(clear),Int32(clear.count),&output,&tag) == 0 else { throw KelvinError.denied }
        return try SealedBox(combined: Data(nonce) + Data(output.prefix(clear.count)) + Data(tag))
    }
    static func open(_ box: SealedBox, using key: SymmetricKey, authenticating aad: Data) throws -> Data {
        guard let data = box.combined else { throw KelvinError.denied }
        let input = Array(data.dropFirst(12).dropLast(16)); var tag = Array(data.suffix(16)), output = [UInt8](repeating:0,count:input.count+16)
        guard kidGCM(0,Array(key.bytes),Array(data.prefix(12)),Array(aad),Int32(aad.count),input,Int32(input.count),&output,&tag) == 0 else { throw KelvinError.denied }
        return Data(output.prefix(input.count))
    }
} }
#endif
func kelvinBase64(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
func kelvinDigest(_ data: Data) -> String { kelvinBase64(Data(SHA256.hash(data: data))) }
func kelvinCanonical<T: Encodable>(_ value: T) throws -> Data { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; return try e.encode(value) }
// CloudKit and local vault contract doubles. Save copies CKAsset bytes and enforces optimistic CAS.
struct CKError: Error { enum Code { case unknownItem, serverRecordChanged, networkFailure }; let code: Code }
typealias CKRecordValue = String
final class CKAsset { let fileURL: URL?; init(fileURL: URL) { self.fileURL = fileURL } }
final class CKRecord {
    struct ID: Hashable { let recordName: String }
    let recordType: String; let recordID: ID; var revision: Int?; var values: [String: Any] = [:]
    init(recordType: String, recordID: ID) { self.recordType = recordType; self.recordID = recordID }
    subscript(key: String) -> Any? { get { values[key] } set { values[key] = newValue } }
    func copy() -> CKRecord { let r = CKRecord(recordType: recordType, recordID: recordID); r.revision = revision; r.values = values; return r }
}
final class CKDatabase {
    var records: [CKRecord.ID: CKRecord] = [:]; var writes = 0; var failNext = false
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    init() { try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: folder) }
    func record(for id: CKRecord.ID) async throws -> CKRecord { guard let r = records[id] else { throw CKError(code: .unknownItem) }; return r.copy() }
    func save(_ record: CKRecord) async throws -> CKRecord {
        if failNext { failNext = false; throw CKError(code: .networkFailure) }
        guard records[record.recordID]?.revision == record.revision else { throw CKError(code: .serverRecordChanged) }
        let copy = record.copy(); copy.revision = (copy.revision ?? 0) + 1
        if let asset = record["asset"] as? CKAsset, let url = asset.fileURL {
            let dest = folder.appendingPathComponent(UUID().uuidString); try FileManager.default.copyItem(at: url, to: dest); copy["asset"] = CKAsset(fileURL: dest)
        }
        records[copy.recordID] = copy; writes += 1; return copy.copy()
    }
}
final class Container { enum Status { case available, unavailable }; var status = Status.available; let privateCloudDatabase = CKDatabase(); func accountStatus() async throws -> Status { status } }
enum KelvinAttachments { static var container = Container() }
final class AppleVault: @unchecked Sendable {
    var docs: [UUID: VaultDocument] = [:]; var baseline: [UUID: KelvinFileIndex] = [:]; var deleted: [UUID: Set<String>] = [:]
    func fileSyncBaseline(workspace: UUID) throws -> KelvinFileIndex? { baseline[workspace] }
    func saveFileSyncBaseline(_ value: KelvinFileIndex, workspace: UUID) throws { baseline[workspace] = value }
    func documentDeletions(workspace: UUID) throws -> Set<String> { deleted[workspace] ?? [] }
    func listDocuments(workspace: UUID) throws -> [VaultDocumentSummary] { docs.values.filter { $0.workspaceID == workspace }.map(\.summary) }
    func revealDocument(_ id: UUID, workspace: UUID) throws -> VaultDocument { guard let d = docs[id], d.workspaceID == workspace else { throw KelvinError.missingRecord }; return d }
    func addDocument(_ d: VaultDocument) throws { guard docs[d.id] == nil, !(deleted[d.workspaceID] ?? []).contains(d.id.uuidString) else { throw KelvinError.denied }; docs[d.id] = d }
    func renameDocument(_ id: UUID, workspace: UUID, title: String) throws { docs[id] = try revealDocument(id, workspace: workspace).renamed(to: title) }
    func categorizeDocument(_ id: UUID, workspace: UUID, category: VaultDocumentCategory) throws { var d = try revealDocument(id, workspace: workspace); d.category = category; docs[id] = d }
    func removeDocument(_ id: UUID, workspace: UUID) throws { docs.removeValue(forKey: id); deleted[workspace, default: []].insert(id.uuidString) }
}
private actor FixtureAuthorization {
    var calls = 0
    func check() throws {
        calls += 1
        if calls >= 6 { throw KelvinError.denied }
    }
}
@main struct IDTransferFixture {
    static func check(_ yes: Bool) { precondition(yes) }
    static func fails(_ action: () throws -> Void) { do { try action(); fatalError("unexpected success") } catch {} }
    static func failsAsync(_ action: () async throws -> Void) async { do { try await action(); fatalError("unexpected success") } catch {} }
    static func main() async throws {
        let w = UUID(), password = "fixture-password-123", secret = "test-secret-not-real"
        let item = try VaultItem(workspace: w, kind: .password, title: "Fixture", username: "fixture", secret: secret)
        let payload = KelvinWalletPayload(items: [item])
        let sealed = try KelvinPassArchive.seal(payload, password: password)
        let another = try KelvinPassArchive.seal(payload, password: password)
        check(sealed != another); check(sealed.range(of: Data(secret.utf8)) == nil)
        check(try KelvinPassArchive.open(sealed, password: password).checked() == payload.checked())
        fails { _ = try KelvinPassArchive.open(sealed, password: "wrong-password") }
        var tampered = sealed; tampered[tampered.count-1] ^= 1
        fails { _ = try KelvinPassArchive.open(tampered, password: password) }
        var altered = sealed; altered[12] ^= 1
        fails { _ = try KelvinPassArchive.open(altered, password: password) }
        fails { _ = try KelvinPassArchive.open(Data(sealed.prefix(10)), password: password) }
        fails { _ = try KelvinPassArchive.seal(payload, password: "short") }
        print("8 encrypted .pass checks passed")
        let root = Data(repeating: 42, count: 32), a = AppleVault(), b = AppleVault(), c = AppleVault()
        let first = KelvinPrivateFileSync(root: root, account: "test-account", vault: a), second = KelvinPrivateFileSync(root: root, account: "test-account", vault: b), third = KelvinPrivateFileSync(root: root, account: "test-account", vault: c)
        let db = KelvinAttachments.container.privateCloudDatabase
        await failsAsync { try await first.verifyRoot(create: false) }
        try await first.verifyRoot(create: true); try await second.verifyRoot(create: false)
        let wrong = KelvinPrivateFileSync(root: Data(repeating: 7,count:32), account: "test-account", vault: b)
        await failsAsync { try await wrong.verifyRoot(create: false) }
        var doc = try VaultDocument(workspace: w, title: "fixture.zip", mediaType: "application/zip", bytes: Data(repeating: 65,count: 9*1024*1024), caption: secret)
        doc.category = .archives; try a.addDocument(doc)
        check(try await first.run(workspaces: [w], check: {}) == 1)
        check(db.records.keys.filter { $0.recordName.hasPrefix("private-part") }.count >= 2)
        let count = db.writes; check(try await first.run(workspaces:[w],check:{}) == 1); check(db.writes == count)
        check(try await second.run(workspaces:[w],check:{}) == 1); check(b.docs[doc.id] == doc)
        check(try await third.run(workspaces:[w],check:{}) == 1)
        for record in db.records.values { if let asset = record["asset"] as? CKAsset, let url = asset.fileURL { check(try Data(contentsOf:url).range(of:Data(secret.utf8)) == nil) } }
        try a.categorizeDocument(doc.id,workspace:w,category:.work)
        check(try await first.run(workspaces:[w],check:{}) == 1)
        check(try await second.run(workspaces:[w],check:{}) == 1); check(b.docs[doc.id]?.category == .work)
        try c.categorizeDocument(doc.id,workspace:w,category:.finance)
        await failsAsync { _ = try await third.run(workspaces:[w],check:{}) }; check(c.docs[doc.id]?.category == .finance)
        try a.removeDocument(doc.id,workspace:w); check(try await first.run(workspaces:[w],check:{}) == 0)
        check(try await second.run(workspaces:[w],check:{}) == 0); check(b.docs.isEmpty)
        await failsAsync { _ = try await third.run(workspaces:[w],check:{}) }; check(!c.docs.isEmpty)
        let fresh = AppleVault(), new = KelvinPrivateFileSync(root:root, account:"test-account",vault:fresh)
        check(try await new.run(workspaces:[w],check:{}) == 0); check(fresh.docs.isEmpty)
        let w2 = UUID(), interrupted = try VaultDocument(workspace:w2,title:"test.txt",mediaType:"text/plain",bytes:Data("fixture".utf8))
        try a.addDocument(interrupted); db.failNext = true
        await failsAsync { _ = try await first.run(workspaces:[w2],check:{}) }; check(a.docs[interrupted.id] != nil)
        check(try await first.run(workspaces:[w2],check:{}) == 1)
        // A session invalidation mid-upload must stop further chunks and never publish the index.
        let w3 = UUID(), large = try VaultDocument(workspace:w3,title:"cancel.zip",mediaType:"application/zip",bytes:Data(repeating:66,count:9*1024*1024))
        try a.addDocument(large)
        let authorization = FixtureAuthorization()
        let oldIndexes = Set(db.records.keys.filter { $0.recordName.hasPrefix("private-index") })
        await failsAsync { _ = try await first.run(workspaces:[w3],check:{ try await authorization.check() }) }
        check(Set(db.records.keys.filter { $0.recordName.hasPrefix("private-index") }) == oldIndexes)
        check(a.docs[large.id] == large)
        check(try await first.run(workspaces:[w3],check:{}) == 1)
        KelvinAttachments.container.status = .unavailable
        await failsAsync { _ = try await first.run(workspaces:[w2],check:{}) }
        print("Encrypted file sync: upload, multi-chunk restore, idempotence, key rejection, category merge, conflict, deletion and retry passed")
    }
}
