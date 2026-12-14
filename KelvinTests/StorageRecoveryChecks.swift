import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

// Test-only envelope with a controllable write failure. Not a cryptographic test.
private final class FixtureCipher: DataCipher, @unchecked Sendable {
    var remaining: Int? = nil
    let tag: UInt8
    init(_ tag: UInt8 = 42) { self.tag = tag }
    func seal(_ data: Data) throws -> Data {
        if let n = remaining { guard n > 0 else { throw KelvinError.denied }; remaining = n - 1 }
        return Data([tag]) + data + Data([data.reduce(UInt8(0), ^)])
    }
    func open(_ data: Data) throws -> Data {
        guard data.count >= 2, data.first == tag else { throw KelvinError.denied }
        let body = Data(data.dropFirst().dropLast())
        guard data.last == body.reduce(UInt8(0), ^) else { throw KelvinError.denied }
        return body
    }
}
@main struct StorageRecoveryChecks {
    static func expectFailure(_ action: () async throws -> Void) async {
        do { try await action(); fatalError("unexpected success") } catch { }
    }
    static func sql(_ file: URL, _ query: String) {
        var db: OpaquePointer?
        precondition(sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        defer { sqlite3_close(db) }
        precondition(sqlite3_exec(db, query, nil, nil, nil) == SQLITE_OK)
    }
    static func main() async throws {
        let fm = FileManager.default, root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true); defer { try? fm.removeItem(at: root) }
        func file(_ name: String) -> URL { root.appendingPathComponent(name) }
        let cipher = FixtureCipher(), primary = file("main.sqlite"), store = try MemoryStore(file: primary, cipher: cipher)
        let workspace = try await store.createWorkspace("Personal")
        let record = MemoryRecord(workspaceID: workspace.id, category: .identity, text: "Original")
        try await store.add(record, workspace: workspace.id)
        let stale = try MemoryStore(file: primary, cipher: cipher)
        let secondOriginal = try await store.createWorkspace("Second")
        try await store.renameWorkspace(secondOriginal.id, name: "  Work  ")
        let second = Workspace(id: secondOriginal.id, name: "Work")
        let renamedSpaces = await store.workspaces()
        precondition(renamedSpaces.contains(second))
        await expectFailure { try await store.renameWorkspace(secondOriginal.id, name: " ") }
        await expectFailure { try await store.renameWorkspace(UUID(), name: "Missing") }
        await expectFailure { _ = try await stale.createWorkspace("Stale writer") }
        await expectFailure { try await stale.exportLocalRecovery(to: file("stale")) }
        precondition(!fm.fileExists(atPath: file("stale").path))
        let backup = file("recovery")
        try await store.exportLocalRecovery(to: backup)
        let before = try Data(contentsOf: backup)
        await expectFailure { try await store.exportLocalRecovery(to: backup) }
        let unchanged = try Data(contentsOf: backup); precondition(unchanged == before)
        await expectFailure { try await store.restoreLocalRecovery(from: backup) }
        let restored = try MemoryStore(file: file("restored"), cipher: cipher)
        try await restored.restoreLocalRecovery(from: backup)
        let records = try await restored.records(workspace.id), workspaces = await restored.workspaces()
        precondition(records == [record] && workspaces == [workspace, second])
        let wrong = try MemoryStore(file: file("wrong"), cipher: FixtureCipher(99))
        await expectFailure { try await wrong.restoreLocalRecovery(from: backup) }
        var damaged = before; damaged[damaged.count - 1] ^= 1; try damaged.write(to: file("damaged"))
        let empty = try MemoryStore(file: file("empty"), cipher: cipher)
        await expectFailure { try await empty.restoreLocalRecovery(from: file("damaged")) }
        let stillEmpty = await empty.workspaces(); precondition(stillEmpty.isEmpty)
        cipher.remaining = 1 // first insert succeeds, second fails; transaction must roll back.
        await expectFailure { try await empty.restoreLocalRecovery(from: backup) }
        cipher.remaining = nil
        let reopenedEmpty = try MemoryStore(file: file("empty"), cipher: cipher)
        let emptyAfterFailure = await reopenedEmpty.workspaces(); precondition(emptyAfterFailure.isEmpty)
        try await reopenedEmpty.restoreLocalRecovery(from: backup)
        // Corrupted/unknown rows are not silently skipped and the file is not replaced.
        let corrupted = file("unknown.sqlite"); try fm.copyItem(at: primary, to: corrupted)
        sql(corrupted, "INSERT INTO encrypted_rows VALUES('unknown','w','','id',0,X'1234')")
        await expectFailure { _ = try MemoryStore(file: corrupted, cipher: cipher) }
        precondition(fm.fileExists(atPath: corrupted.path))
        let wrongRow = file("swapped.sqlite"); try fm.copyItem(at: primary, to: wrongRow)
        sql(wrongRow, "UPDATE encrypted_rows SET position=position+5 WHERE kind='record'")
        await expectFailure { _ = try MemoryStore(file: wrongRow, cipher: cipher) }
        // Missing primary with a migration backup is not treated as a fresh account.
        let missing = file("missing"); try before.write(to: missing.appendingPathExtension("pre-clean-backup"))
        await expectFailure { _ = try MemoryStore(file: missing, cipher: cipher) }
        precondition(!fm.fileExists(atPath: missing.path))
        // Failed migration cannot replace an existing encrypted original or stale backup.
        let legacy = file("legacy"), old = MemoryState(workspaces: [workspace], records: [record])
        let original = try cipher.seal(JSONEncoder().encode(old)); try original.write(to: legacy)
        try Data([1,2,3]).write(to: legacy.appendingPathExtension("pre-clean-backup"))
        await expectFailure { _ = try MemoryStore(file: legacy, cipher: cipher) }
        let preserved = try Data(contentsOf: legacy); precondition(preserved == original)
        print("Storage recovery: stale writer, stale export, verified backup, no overwrite, nonempty restore, roundtrip, wrong key, corruption, atomic rollback, unknown row, swapped row, missing primary, migration preservation — passed")
    }
}
