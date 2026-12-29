"""Compile the exact AppState settings methods against real SQLite storage and a test-only vault.
Not a SwiftUI/Xcode or cryptography integration test."""
from kelvin_state_source import state_source, feature
from pathlib import Path
import subprocess, tempfile, unittest
ROOT=Path(__file__).resolve().parents[1]
class SettingsMemory(unittest.TestCase):
    def test_scoped_memory_mutations(self):
        source=feature('Memory')
        methods=source[source.index('    func memoryRecords(in context:'):source.rfind('\n}')]
        harness='''import Foundation
private struct FixtureCipher: DataCipher { func seal(_ data: Data) throws -> Data { data }; func open(_ data: Data) throws -> Data { data } }
struct FixtureVault { func protectedValues() async throws -> [String] { ["fixture-secret-123456"] } }
@MainActor final class AppState {
    var initialRestoreComplete = true, sessionExpired = false, cloudConflict = false
    private var ledger = KelvinOperationLedger()
    var busy: Bool { ledger.activeCount != 0 }
    func beginOperation(_ kind: KelvinOperationKind) -> KelvinOperationLease? { ledger.begin(kind) }
    func endOperation(_ lease: KelvinOperationLease) { ledger.end(lease) }
    var store: MemoryStore?
    let vault = FixtureVault()
    var workspaces: [Workspace] = []
    var workspace: UUID?
    var memoryRevision = UUID()
    var vaultAuthorizationEpoch = UUID(), authorized = true
    func checkTransfer(_ epoch: UUID) throws {
        guard vaultAuthorizationEpoch == epoch, authorized else { throw KelvinError.denied }
    }
    var syncCount = 0
    func scheduleCloudSync() { syncCount += 1 }
    func refresh(_ context: UUID) async throws { guard workspace == context else { throw KelvinError.wrongWorkspace }; memoryRevision = UUID(); scheduleCloudSync() }
'''+methods+'''}
@main struct Test {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("memory.enc")
        let store = try MemoryStore(file: file, cipher: FixtureCipher())
        let personal = try await store.createWorkspace("Personal"), project = try await store.createWorkspace("Project")
        let state = AppState(); state.store = store; state.workspaces = [personal,project]; state.workspace = personal.id
        try await state.saveMemory(in: personal.id, original: nil, category: .identity, text: "User information", share: false)
        try await state.saveMemory(in: project.id, original: nil, category: .decisions, text: "Project decision", share: true)
        let a = try await state.memoryRecords(in: personal.id), b = try await state.memoryRecords(in: project.id)
        precondition(a.count == 1 && b.count == 1 && a[0].category == .identity && b[0].category == .decisions)
        precondition(state.workspace == personal.id && state.syncCount == 2 && !state.busy)
        let revision = state.memoryRevision
        try await state.saveMemory(in: project.id, original: b[0], category: .decisions, text: "New decision", share: false)
        let edited = try await state.memoryRecords(in: project.id)
        precondition(edited[0].text == "New decision" && edited[0].revisions.first?.text == "Project decision" && !edited[0].shareWithModels)
        precondition(state.memoryRevision != revision && state.workspace == personal.id)
        do { try await state.saveMemory(in: project.id, original: b[0], category: .decisions, text: "Stale", share: true); fatalError("stale accepted") } catch KelvinError.invalidInput {}
        do { try await state.saveMemory(in: personal.id, original: edited[0], category: .identity, text: "Cross context", share: true); fatalError("foreign edit accepted") } catch KelvinError.invalidInput {}
        do { try await state.saveMemory(in: personal.id, original: nil, category: .identity, text: "fixture-secret-123456", share: true); fatalError("secret accepted") } catch KelvinError.denied {}
        do { try await state.deleteMemory(edited[0], in: personal.id); fatalError("foreign deletion accepted") } catch KelvinError.denied {}
        state.cloudConflict = true
        do { try await state.deleteMemory(edited[0], in: project.id); fatalError("conflict write accepted") } catch KelvinError.denied {}
        state.cloudConflict = false
        let unchanged = try await state.memoryRecords(in: personal.id); precondition(unchanged == a)
        let snapshot = await store.cloudState(); let other = try MemoryStore(file: root.appendingPathComponent("other"), cipher: FixtureCipher()); try await other.restoreCloud(snapshot)
        let restored = try await other.records(project.id); precondition(restored == edited)
        try await state.deleteMemory(edited[0], in: project.id)
        let after = try await state.memoryRecords(in: project.id), still = try await state.memoryRecords(in: personal.id)
        precondition(after.isEmpty && still == a && !state.busy && state.workspace == personal.id)
        state.authorized = false
        do { _ = try await state.memoryRecords(in: personal.id); fatalError("locked read") } catch KelvinError.denied {}
        do { try await state.saveMemory(in: personal.id, original: nil, category: .identity, text: "Stale edit", share: false); fatalError("locked save") } catch KelvinError.denied {}
        do { try await state.deleteMemory(a[0], in: personal.id); fatalError("locked deletion") } catch KelvinError.denied {}
        print("14 scoped settings memory scenarios passed")
    }
}
'''
        with tempfile.TemporaryDirectory() as tmp:
            f=Path(tmp)/'Test.swift'; f.write_text(harness); exe=Path(tmp)/'test'
            files=['Kelvin/App/KelvinOperationLedger.swift','Kelvin/Core/Domain.swift','Kelvin/Core/Provider.swift','Kelvin/Core/MemoryPackage.swift','Kelvin/Core/ExecutionDomain.swift','Kelvin/Sources/KelvinEngine/Store.swift','Kelvin/Sources/KelvinEngine/EncryptedMemoryDatabase.swift']
            subprocess.run(['swiftc','-swift-version','5','-I',str(ROOT/'Kelvin/Sources/CSQLite'),*[str(ROOT/x) for x in files],str(f),'-o',str(exe)],check=True,timeout=60)
            subprocess.run([str(exe)],check=True,timeout=20)
if __name__=='__main__': unittest.main()
