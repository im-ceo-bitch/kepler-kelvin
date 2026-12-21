"""Run real SQLite and document filesystem code with test-only cipher/keychain substitutes."""
from pathlib import Path
import subprocess
import tempfile
import unittest
ROOT=Path(__file__).resolve().parents[1]
CORE=[str(ROOT/'Kelvin/Core'/f'{x}.swift') for x in ('Domain','Provider','MemoryPackage','ExecutionDomain')]
ENGINE=ROOT/'Kelvin/Sources/KelvinEngine'
class StorageRecovery(unittest.TestCase):
    def run_swift(self, sources):
        with tempfile.TemporaryDirectory() as tmp:
            exe=Path(tmp)/'test'
            subprocess.run(['swiftc','-swift-version','5','-I',str(ROOT/'Kelvin/Sources/CSQLite'),*CORE,*map(str,sources),'-o',str(exe)],check=True,timeout=90)
            subprocess.run([str(exe)],check=True,timeout=30)
    def test_sqlite_recovery(self):
        self.run_swift([ENGINE/'Store.swift',ENGINE/'EncryptedMemoryDatabase.swift',ROOT/'KelvinTests/StorageRecoveryChecks.swift'])
    def test_document_recovery(self):
        source=(ENGINE/'AppleVault.swift').read_text()
        methods=source[source.index('    private func decodeDocument('):source.index('    public func memoryCipher(')]
        harness='''import Foundation
struct AppleCipher {
    func seal(_ data: Data) throws -> Data { Data([42]) + data }
    func open(_ data: Data) throws -> Data { guard data.first == 42 else { throw KelvinError.denied }; return Data(data.dropFirst()) }
}
final class FixtureVault {
    let root: URL; let lock = NSLock(); var tombstones: [String: Data] = [:]
    init(root: URL) { self.root = root }
    func documentDirectory(_ workspace: UUID) throws -> URL { let folder = root.appendingPathComponent(workspace.uuidString); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); return folder }
    func documentCipher(_ workspace: UUID, create: Bool) throws -> AppleCipher { AppleCipher() }
    func documentDeletionName(_ id: UUID, workspace: UUID) -> String { workspace.uuidString + id.uuidString }
    func read(_ name: String) throws -> Data { guard let value = tombstones[name] else { throw KelvinError.noCredential }; return value }
    func save(_ data: Data, account: String) throws { tombstones[account] = data }
'''+methods+'''}
@main struct Check {
    static func fails(_ action: () throws -> Void) { do { try action(); fatalError("unexpected success") } catch {} }
    static func main() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let vault = FixtureVault(root: root), w = UUID(), folder = try vault.documentDirectory(w)
        let doc = try VaultDocument(workspace: w, title: "test.txt", mediaType: "text/plain", bytes: Data("hello".utf8))
        let other = try VaultDocument(workspace: w, title: "other.txt", mediaType: "text/plain", bytes: Data("other".utf8))
        func body(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString).appendingPathExtension("kvdoc") }
        func meta(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString).appendingPathExtension("kvmeta") }
        try vault.addDocument(doc)
        let large = try VaultDocument(workspace: w, title: "large.bin", mediaType: "application/octet-stream", bytes: Data(repeating: 7, count: 128 * 1024))
        try vault.addDocument(large)
        fails { _ = try vault.revealDocument(large.id, workspace: w, maximumBytes: 16 * 1024) }
        let fullRead = try vault.revealDocument(large.id, workspace: w)
        precondition(fullRead.bytes == large.bytes)
        try Data(repeating: 0, count: 129 * 1024).write(to: meta(large.id))
        let repaired = try vault.listDocuments(workspace: w)
        precondition(repaired.contains(where: { $0.id == large.id && $0.byteCount == large.bytes.count }))
        let repairedRead = try vault.revealDocument(large.id, workspace: w)
        precondition(repairedRead.bytes == large.bytes)
        try vault.removeDocument(large.id, workspace: w)
        try vault.categorizeDocument(doc.id, workspace: w, category: .work)
        try fm.removeItem(at: meta(doc.id))
        let category = try vault.revealDocument(doc.id, workspace: w).category; precondition(category == .work)
        try vault.renameDocument(doc.id, workspace: w, title: "renamed.txt")
        let renamed = try vault.revealDocument(doc.id, workspace: w); precondition(renamed.title == "renamed.txt" && renamed.category == .work && renamed.bytes == doc.bytes)
        let target = UUID()
        let copy = try renamed.copied(to: target)
        precondition(copy.id != renamed.id && copy.workspaceID == target && copy.category == renamed.category && copy.bytes == renamed.bytes)
        try vault.addDocument(copy)
        let verified = try vault.revealDocument(copy.id, workspace: target)
        precondition(verified == copy)
        fails { _ = try vault.revealDocument(copy.id, workspace: w) }
        fails { _ = try vault.revealDocument(doc.id, workspace: target) }
        let duplicate = try renamed.copied(to: w)
        try vault.addDocument(duplicate)
        let duplicateRead = try vault.revealDocument(duplicate.id, workspace: w)
        precondition(duplicateRead == duplicate && duplicate.id != renamed.id)
        try vault.removeDocument(duplicate.id, workspace: w)
        fails { try vault.addDocuments([other, doc]) }
        precondition(!fm.fileExists(atPath: body(other.id).path))
        // Simulate termination after one file of a new batch was written.
        try AppleCipher().seal(JSONEncoder().encode(other)).write(to: body(other.id))
        let marker = folder.appendingPathComponent(".kelvin-document-batch-v1")
        try AppleCipher().seal(JSONSerialization.data(withJSONObject: ["workspace":w.uuidString,"ids":[other.id.uuidString]])).write(to: marker)
        let recovered = try vault.listDocuments(workspace: w); precondition(recovered.map(\\.id) == [doc.id] && !fm.fileExists(atPath: marker.path) && !fm.fileExists(atPath: body(other.id).path))
        let oldBytes = try Data(contentsOf: body(doc.id))
        try vault.removeDocument(doc.id, workspace: w)
        try oldBytes.write(to: body(doc.id)) // simulate a failed physical cleanup after tombstone
        let visible = try vault.listDocuments(workspace: w); precondition(visible.isEmpty)
        fails { _ = try vault.revealDocument(doc.id, workspace: w) }
        fails { try vault.addDocument(doc) }
        let movedRead = try vault.revealDocument(copy.id, workspace: target)
        precondition(movedRead == copy)
        try Data([0]).write(to: marker)
        fails { _ = try vault.listDocuments(workspace: w) }
        precondition(fm.fileExists(atPath: marker.path))
        print("Document filesystem: category recovery, rename, duplicate batch protection, interrupted batch rollback, tombstone visibility, corrupt journal fail-closed — passed")
    }
}
'''
        with tempfile.TemporaryDirectory() as tmp:
            f=Path(tmp)/'DocumentCheck.swift'; f.write_text(harness)
            self.run_swift([ENGINE/'VaultItem.swift', f])
if __name__=='__main__': unittest.main()
