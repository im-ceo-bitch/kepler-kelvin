import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// Retains the legacy Codable shape so installed versions can migrate without an export.
struct MemoryState: Codable, Sendable, Equatable {
    var version = 1
    var workspaces: [Workspace] = []
    var records: [MemoryRecord] = []
    var conversations: [Conversation] = []
    var links: [MemoryLink]? = nil
    var deletedMemory: [MemoryDeletion]? = nil
}

struct MemoryDeletion: Codable, Sendable, Equatable {
    let id: UUID
    let workspaceID: UUID
}

/// SQLite contains only encrypted payloads and opaque routing metadata. An envelope
/// binds each ciphertext to its row identity and ordering; swapping rows is rejected.
/// Only changed rows are encoded/sealed on a commit. The actor is the sole writer.
final class EncryptedMemoryDatabase {
    private enum Payload: Codable, Equatable {
        case workspace(Workspace), record(MemoryRecord), conversation(Conversation), message(Message), link(MemoryLink), memoryDeletion(MemoryDeletion)
    }
    private struct Identity: Codable, Hashable {
        let kind: String, workspace: String, parent: String, id: String
    }
    private struct Row: Codable, Equatable {
        let key: Identity
        let position: Int
        let payload: Payload
    }
    private let cipher: any DataCipher
    private var db: OpaquePointer?
    private var observedDataVersion: Int64?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let magic = Data("SQLite format 3\u{0}".utf8)

    static func open(file: URL, cipher: any DataCipher) throws -> (EncryptedMemoryDatabase, MemoryState) {
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: file.path) {
            let h = try FileHandle(forReadingFrom: file); defer { try? h.close() }; let prefix = try h.read(upToCount: 16)
            if prefix == magic { let db = try EncryptedMemoryDatabase(file: file, cipher: cipher, create: false); return (db, try db.read()) }
            // Legacy encrypted snapshot: never overwrite until the new database is committed and verified.
            let legacyBytes = try Data(contentsOf: file)
            let legacy = try JSONDecoder().decode(MemoryState.self, from: cipher.open(legacyBytes))
            guard legacy.version == 1 else { throw KelvinError.unsupportedVersion }
            let temp = file.deletingLastPathComponent().appendingPathComponent(".kelvin-migrate-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: temp); try? fm.removeItem(atPath: temp.path + "-journal") }
            do {
                let candidate = try EncryptedMemoryDatabase(file: temp, cipher: cipher, create: true)
                try candidate.write(from: MemoryState(), to: legacy)
                let restored = try candidate.read()
                guard try rows(restored) == rows(legacy) else { throw KelvinError.invalidResponse }
                try candidate.close()
            }
            // Same-directory POSIX rename is atomic; a failed migration leaves the old encrypted file in place.
            let backup = file.appendingPathExtension("pre-clean-backup")
            // Publish the verified original without a partial-copy window or overwrite.
            if !fm.fileExists(atPath: backup.path) { try publishNew(legacyBytes, at: backup) }
            guard try Data(contentsOf: backup) == legacyBytes, try Data(contentsOf: file) == legacyBytes else { throw KelvinError.busy }
            let result = temp.path.withCString { source in file.path.withCString { destination in rename(source, destination) } }
            guard result == 0 else { throw KelvinError.denied }
            let db = try EncryptedMemoryDatabase(file: file, cipher: cipher, create: false)
            return (db, try db.read())
        }
        guard !fm.fileExists(atPath: file.appendingPathExtension("pre-clean-backup").path) else { throw KelvinError.denied }
        // A killed process must not leave a zero-byte or half-created live database.
        let temp = file.deletingLastPathComponent().appendingPathComponent(".kelvin-create-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: temp); try? fm.removeItem(atPath: temp.path + "-journal") }
        let candidate = try EncryptedMemoryDatabase(file: temp, cipher: cipher, create: true)
        _ = try candidate.read(); try candidate.close()
        try linkNew(temp, to: file)
        // Finish publishing before opening the live connection. Removing the
        // second link after sqlite3_open_v2 changes the vnode under SQLite and
        // can make the first BEGIN IMMEDIATE fail with SQLITE_IOERR_VNODE.
        // Only unlink our staging name. The no-replace destination stays intact.
        try fm.removeItem(at: temp)
        let db = try EncryptedMemoryDatabase(file: file, cipher: cipher, create: false)
        return (db, try db.read())
    }
    // Same-directory hard link is an atomic no-replace publication on APFS/SQLite hosts.
    private static func linkNew(_ source: URL, to destination: URL) throws {
        let result = source.path.withCString { src in destination.path.withCString { dst in link(src, dst) } }
        guard result == 0 else { throw KelvinError.denied }
    }
    private static func publishNew(_ bytes: Data, at destination: URL) throws {
        let temp = destination.deletingLastPathComponent().appendingPathComponent(".kelvin-backup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        #if os(iOS)
        try bytes.write(to: temp, options: [.atomic, .completeFileProtection])
        #else
        try bytes.write(to: temp, options: [.atomic])
        #endif
        let handle = try FileHandle(forWritingTo: temp); defer { try? handle.close() }; try handle.synchronize()
        try linkNew(temp, to: destination)
    }
    private struct RecoveryEnvelope: Codable {
        let format: String
        let state: MemoryState
    }
    // Explicit device-key-bound recovery copy; never auto-restore stale secrets.
    func exportRecovery(to destination: URL, expected: MemoryState) throws {
        guard try dataVersion() == observedDataVersion else { throw KelvinError.busy }
        let current = try read()
        guard try Self.rows(current) == Self.rows(expected) else { throw KelvinError.busy }
        let sealed = try cipher.seal(JSONEncoder().encode(RecoveryEnvelope(format: "kelvin-memory-recovery-v1", state: current)))
        guard !sealed.isEmpty, sealed.count <= 128 * 1024 * 1024 else { throw KelvinError.budgetExceeded }
        let verified = try decodeRecovery(sealed)
        guard try Self.rows(verified) == Self.rows(current) else { throw KelvinError.denied }
        try Self.publishNew(sealed, at: destination)
    }
    func decodeRecovery(_ sealed: Data) throws -> MemoryState {
        guard !sealed.isEmpty, sealed.count <= 128 * 1024 * 1024 else { throw KelvinError.invalidInput }
        let envelope = try JSONDecoder().decode(RecoveryEnvelope.self, from: cipher.open(sealed))
        let state = envelope.state
        guard envelope.format == "kelvin-memory-recovery-v1", state.version == 1 else { throw KelvinError.unsupportedVersion }
        _ = try Self.rows(state)
        try Self.validateReferences(state)
        return state
    }
    private static func validateReferences(_ state: MemoryState) throws {
        let valid = Set(state.workspaces.map(\.id))
        guard valid.count == state.workspaces.count, state.records.allSatisfy({ valid.contains($0.workspaceID) }), state.conversations.allSatisfy({ valid.contains($0.workspaceID) }), (state.links ?? []).allSatisfy({ valid.contains($0.workspaceID) }), (state.deletedMemory ?? []).allSatisfy({ valid.contains($0.workspaceID) }) else { throw KelvinError.denied }
    }
    private init(file: URL, cipher: any DataCipher, create: Bool) throws {
        self.cipher = cipher
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | (create ? SQLITE_OPEN_CREATE : 0)
        guard sqlite3_open_v2(file.path, &db, flags, nil) == SQLITE_OK else { if let db { sqlite3_close(db) }; db = nil; throw KelvinError.denied }
        do {
            sqlite3_busy_timeout(db, 5000)
            try execute("PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON;")
            if create {
                try execute("BEGIN IMMEDIATE; CREATE TABLE encrypted_rows(kind TEXT NOT NULL, workspace TEXT NOT NULL, parent TEXT NOT NULL, id TEXT NOT NULL, position INTEGER NOT NULL CHECK(position>=0), payload BLOB NOT NULL, PRIMARY KEY(kind,workspace,parent,id)); CREATE INDEX workspace_rows ON encrypted_rows(workspace,kind,parent,position); PRAGMA user_version=1; COMMIT;")
                #if os(iOS)
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
                #endif
            }
            let version = try prepare("PRAGMA user_version"); defer { sqlite3_finalize(version) }
            guard sqlite3_step(version) == SQLITE_ROW, sqlite3_column_int(version, 0) == 1 else { throw KelvinError.unsupportedVersion }
            let integrity = try prepare("PRAGMA quick_check(1)"); defer { sqlite3_finalize(integrity) }
            guard sqlite3_step(integrity) == SQLITE_ROW, try text(integrity, 0) == "ok", sqlite3_step(integrity) == SQLITE_DONE else { throw KelvinError.denied }
            observedDataVersion = try dataVersion()
        } catch { if let db { sqlite3_close(db) }; db = nil; throw error }
    }
    deinit { if let db { sqlite3_close(db) } }
    private func close() throws { guard let db, sqlite3_close(db) == SQLITE_OK else { throw KelvinError.denied }; self.db = nil }
    private func execute(_ sql: String) throws { guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw KelvinError.denied } }
    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw KelvinError.invalidResponse }; return statement
    }
    private func bind(_ text: String, to statement: OpaquePointer, at index: Int32) throws {
        guard sqlite3_bind_text(statement, index, text, -1, Self.transient) == SQLITE_OK else { throw KelvinError.denied }
    }
    private func bind(_ key: Identity, to statement: OpaquePointer) throws { try bind(key.kind,to:statement,at:1); try bind(key.workspace,to:statement,at:2); try bind(key.parent,to:statement,at:3); try bind(key.id,to:statement,at:4) }
    private func text(_ statement: OpaquePointer, _ column: Int32) throws -> String {
        guard let value = sqlite3_column_text(statement,column) else { throw KelvinError.invalidResponse }; return String(cString: value)
    }
    private static func rows(_ state: MemoryState) throws -> [Identity: Row] {
        var result: [Identity: Row] = [:]
        func add(_ kind: String, _ workspace: UUID, _ id: UUID, _ position: Int, _ payload: Payload, parent: UUID? = nil) throws {
            let key = Identity(kind:kind,workspace:workspace.uuidString,parent:parent?.uuidString ?? "",id:id.uuidString)
            guard result[key] == nil else { throw KelvinError.invalidResponse }; result[key] = Row(key:key,position:position,payload:payload)
        }
        for (i,w) in state.workspaces.enumerated() { try add("workspace",w.id,w.id,i,.workspace(w)) }
        for (i,r) in state.records.enumerated() { try add("record",r.workspaceID,r.id,i,.record(r)) }
        for (i,c) in state.conversations.enumerated() {
            var meta = c; meta.messages = []; try add("conversation",c.workspaceID,c.id,i,.conversation(meta))
            for (j,m) in c.messages.enumerated() { try add("message",c.workspaceID,m.id,j,.message(m),parent:c.id) }
        }
        for (i,l) in (state.links ?? []).enumerated() { try add("link",l.workspaceID,l.id,i,.link(l)) }
        for (i,d) in (state.deletedMemory ?? []).enumerated() { try add("memoryDeletion",d.workspaceID,d.id,i,.memoryDeletion(d)) }
        return result
    }
    private func dataVersion() throws -> Int64 {
        let statement = try prepare("PRAGMA data_version"); defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw KelvinError.invalidResponse }
        return sqlite3_column_int64(statement, 0)
    }
    // Append a small batch without traversing or re-encoding the entire account.
    // The encrypted row envelope is identical to the original database format.
    func append(to conversation: Conversation, position: Int, startingAt: Int, messages: [Message], create: Bool) throws {
        var rows: [Row] = []
        let workspace = conversation.workspaceID.uuidString, parent = conversation.id.uuidString
        if create {
            var metadata = conversation; metadata.messages = []
            rows.append(Row(key: Identity(kind: "conversation", workspace: workspace, parent: "", id: parent), position: position, payload: .conversation(metadata)))
        }
        for (i,message) in messages.enumerated() {
            rows.append(Row(key: Identity(kind: "message", workspace: workspace, parent: parent, id: message.id.uuidString), position: startingAt+i, payload: .message(message)))
        }
        try execute("BEGIN IMMEDIATE")
        do {
            guard try dataVersion() == observedDataVersion else { throw KelvinError.busy }
            let put = try prepare("INSERT INTO encrypted_rows(kind,workspace,parent,id,position,payload) VALUES(?,?,?,?,?,?)"); defer { sqlite3_finalize(put) }
            let encoder = JSONEncoder()
            for row in rows {
                let bytes = try cipher.seal(encoder.encode(row)); guard !bytes.isEmpty, bytes.count <= 64_000_000 else { throw KelvinError.invalidInput }
                sqlite3_reset(put); sqlite3_clear_bindings(put); try bind(row.key, to: put)
                guard sqlite3_bind_int64(put,5,Int64(row.position)) == SQLITE_OK else { throw KelvinError.denied }
                let code = bytes.withUnsafeBytes { sqlite3_bind_blob(put,6,$0.baseAddress,Int32(bytes.count),Self.transient) }
                guard code == SQLITE_OK, sqlite3_step(put) == SQLITE_DONE else { throw KelvinError.denied }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    func replaceMessage(_ message: Message, conversation: Conversation, position: Int) throws {
        let key = Identity(kind: "message", workspace: conversation.workspaceID.uuidString, parent: conversation.id.uuidString, id: message.id.uuidString)
        let row = Row(key: key, position: position, payload: .message(message))
        let bytes = try cipher.seal(JSONEncoder().encode(row)); guard !bytes.isEmpty, bytes.count <= 64_000_000 else { throw KelvinError.invalidInput }
        try execute("BEGIN IMMEDIATE")
        do {
            guard try dataVersion() == observedDataVersion else { throw KelvinError.busy }
            let put = try prepare("UPDATE encrypted_rows SET payload=?6 WHERE kind=?1 AND workspace=?2 AND parent=?3 AND id=?4 AND position=?5"); defer { sqlite3_finalize(put) }
            try bind(key, to: put)
            guard sqlite3_bind_int64(put, 5, Int64(position)) == SQLITE_OK else { throw KelvinError.denied }
            let code = bytes.withUnsafeBytes { sqlite3_bind_blob(put, 6, $0.baseAddress, Int32(bytes.count), Self.transient) }
            guard code == SQLITE_OK, sqlite3_step(put) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw KelvinError.missingRecord }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    func write(from old: MemoryState, to new: MemoryState) throws {
        try Self.validateReferences(new)
        let before = try Self.rows(old), after = try Self.rows(new)
        try execute("BEGIN IMMEDIATE")
        do {
            guard try dataVersion() == observedDataVersion else { throw KelvinError.busy }
            let remove = try prepare("DELETE FROM encrypted_rows WHERE kind=? AND workspace=? AND parent=? AND id=?"); defer { sqlite3_finalize(remove) }
            let put = try prepare("INSERT INTO encrypted_rows(kind,workspace,parent,id,position,payload) VALUES(?,?,?,?,?,?) ON CONFLICT(kind,workspace,parent,id) DO UPDATE SET position=excluded.position,payload=excluded.payload"); defer { sqlite3_finalize(put) }
            for key in before.keys where after[key] == nil {
                sqlite3_reset(remove); sqlite3_clear_bindings(remove); try bind(key,to:remove); guard sqlite3_step(remove) == SQLITE_DONE else { throw KelvinError.denied }
            }
            let encoder = JSONEncoder()
            for (key,row) in after where before[key] != row {
                let bytes = try cipher.seal(encoder.encode(row)); guard !bytes.isEmpty, bytes.count <= 64_000_000 else { throw KelvinError.invalidInput }
                sqlite3_reset(put); sqlite3_clear_bindings(put); try bind(key,to:put)
                guard sqlite3_bind_int64(put,5,Int64(row.position)) == SQLITE_OK else { throw KelvinError.denied }
                let code = bytes.withUnsafeBytes { sqlite3_bind_blob(put,6,$0.baseAddress,Int32(bytes.count),Self.transient) }
                guard code == SQLITE_OK, sqlite3_step(put) == SQLITE_DONE else { throw KelvinError.denied }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }
    func read() throws -> MemoryState {
        let before = try dataVersion()
        guard before == observedDataVersion else { throw KelvinError.busy }
        let statement = try prepare("SELECT kind,workspace,parent,id,position,payload FROM encrypted_rows ORDER BY kind,position,id"); defer { sqlite3_finalize(statement) }
        var state = MemoryState(), messages: [Identity: [Message]] = [:], actual: [Identity: Row] = [:]
        let decoder = JSONDecoder()
        while true {
            let code = sqlite3_step(statement); if code == SQLITE_DONE { break }; guard code == SQLITE_ROW else { throw KelvinError.invalidResponse }
            let identity = try Identity(kind:text(statement,0),workspace:text(statement,1),parent:text(statement,2),id:text(statement,3))
            let position = sqlite3_column_int64(statement,4), size = sqlite3_column_bytes(statement,5)
            guard position >= 0, size > 0, size <= 64_000_000, let ptr = sqlite3_column_blob(statement,5) else { throw KelvinError.invalidResponse }
            let row = try decoder.decode(Row.self,from:cipher.open(Data(bytes:ptr,count:Int(size))))
            guard row.key == identity, row.position == position, actual[identity] == nil else { throw KelvinError.denied }; actual[identity] = row
            switch row.payload {
            case .workspace(let w): state.workspaces.append(w)
            case .record(let r): state.records.append(r)
            case .conversation(let c): state.conversations.append(c)
            case .message(let m): messages[Identity(kind:"conversation",workspace:identity.workspace,parent:"",id:identity.parent),default:[]].append(m)
            case .link(let l): state.links = (state.links ?? []) + [l]
            case .memoryDeletion(let d): state.deletedMemory = (state.deletedMemory ?? []) + [d]
            }
        }
        for i in state.conversations.indices {
            let c = state.conversations[i], key = Identity(kind:"conversation",workspace:c.workspaceID.uuidString,parent:"",id:c.id.uuidString)
            state.conversations[i].messages = messages.removeValue(forKey:key) ?? []
        }
        try Self.validateReferences(state)
        guard messages.isEmpty, try Self.rows(state) == actual else { throw KelvinError.denied }
        guard try dataVersion() == before else { throw KelvinError.busy }
        observedDataVersion = before
        return state
    }
}
