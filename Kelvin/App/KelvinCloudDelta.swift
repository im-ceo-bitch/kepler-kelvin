import Foundation

// Transport only: encrypted-at-rest server snapshots still have the same privacy boundary.
extension MemoryDeletion: Identifiable {}

struct KelvinCollectionDelta<T: Codable & Equatable & Identifiable>: Codable where T.ID == UUID {
    let upserts: [T]
    let removed: [UUID]
    let order: [UUID]?
    let absent: Bool?

    static func between(_ before: [T]?, _ after: [T]?) throws -> Self? {
        guard before != after else { return nil }
        let old = before ?? [], new = after ?? []
        let oldMap = try indexed(old), newMap = try indexed(new)
        let upserts = new.filter { oldMap[$0.id] != $0 }
        let removed = old.filter { newMap[$0.id] == nil }.map(\.id)
        let natural = old.filter { newMap[$0.id] != nil }.map(\.id) + upserts.filter { oldMap[$0.id] == nil }.map(\.id)
        return Self(upserts: upserts, removed: removed, order: natural == new.map(\.id) ? nil : new.map(\.id), absent: after == nil ? true : nil)
    }
    func apply(_ before: [T]?, optional: Bool = false) throws -> [T]? {
        let old = before ?? []
        var map = try Self.indexed(old), natural = old.map(\.id), seen = Set<UUID>()
        for id in removed {
            guard seen.insert(id).inserted, map.removeValue(forKey: id) != nil else { throw KelvinError.invalidResponse }
        }
        natural.removeAll { map[$0] == nil }
        for item in upserts {
            guard seen.insert(item.id).inserted else { throw KelvinError.invalidResponse }
            if map[item.id] == nil { natural.append(item.id) }; map[item.id] = item
        }
        let ids = order ?? natural
        guard ids.count == map.count, Set(ids).count == map.count, ids.allSatisfy({ map[$0] != nil }) else { throw KelvinError.invalidResponse }
        if absent == true { guard optional, map.isEmpty else { throw KelvinError.invalidResponse }; return nil }
        return try ids.map { id in guard let item = map[id] else { throw KelvinError.invalidResponse }; return item }
    }
    private static func indexed(_ values: [T]) throws -> [UUID:T] {
        var result: [UUID:T] = [:]
        for value in values { guard result.updateValue(value, forKey: value.id) == nil else { throw KelvinError.invalidResponse } }
        return result
    }
    // Conservative three-way merge. A conflicting edit/delete or competing reorder is never silently resolved.
    static func merge(_ base: [T]?, _ local: [T]?, _ remote: [T]?) throws -> [T]? {
        if local == remote { return local }; if local == base { return remote }; if remote == base { return local }
        guard let local, let remote else { throw KelvinSyncConflict.overlap }
        let original = base ?? [], b = try indexed(original), l = try indexed(local), r = try indexed(remote)
        var merged: [UUID:T] = [:]
        for id in Set(b.keys).union(l.keys).union(r.keys) {
            if l[id] == r[id] { merged[id] = l[id] }
            else if l[id] == b[id] { merged[id] = r[id] }
            else if r[id] == b[id] { merged[id] = l[id] }
            else { throw KelvinSyncConflict.overlap }
        }
        // Preserve existing order; if either side reordered surviving base rows, ask explicitly.
        for side in [local, remote] {
            let ids = Set(side.map(\.id))
            guard side.filter({ b[$0.id] != nil }).map(\.id) == original.filter({ ids.contains($0.id) }).map(\.id) else { throw KelvinSyncConflict.overlap }
        }
        var ids = remote.map(\.id).filter { merged[$0] != nil }; let known = Set(ids)
        ids += local.map(\.id).filter { merged[$0] != nil && !known.contains($0) }
        guard ids.count == merged.count else { throw KelvinError.invalidResponse }
        return try ids.map { id in guard let item = merged[id] else { throw KelvinError.invalidResponse }; return item }
    }
}
enum KelvinSyncConflict: Error { case overlap }
struct KelvinCloudDelta: Codable {
    let workspaces: KelvinCollectionDelta<Workspace>?
    let records: KelvinCollectionDelta<MemoryRecord>?
    let conversations: KelvinCollectionDelta<Conversation>?
    let links: KelvinCollectionDelta<MemoryLink>?
    let deletedMemory: KelvinCollectionDelta<MemoryDeletion>?
    let preferences: KelvinPreferences?
    init(from before: KelvinCloudSnapshot, to after: KelvinCloudSnapshot) throws {
        guard before.version == after.version, after.version == 1 else { throw KelvinError.invalidResponse }
        workspaces = try .between(before.workspaces, after.workspaces)
        records = try .between(before.records, after.records)
        conversations = try .between(before.conversations, after.conversations)
        links = try .between(before.links, after.links)
        deletedMemory = try .between(before.deletedMemory, after.deletedMemory)
        preferences = before.preferences == after.preferences ? nil : after.preferences
    }
    func apply(to before: KelvinCloudSnapshot) throws -> KelvinCloudSnapshot {
        guard before.version == 1 else { throw KelvinError.invalidResponse }
        var resultState = before.state
        if let workspaces { guard let value = try workspaces.apply(resultState.workspaces) else { throw KelvinError.invalidResponse }; resultState.workspaces = value }
        if let records { guard let value = try records.apply(resultState.records) else { throw KelvinError.invalidResponse }; resultState.records = value }
        if let conversations { guard let value = try conversations.apply(resultState.conversations) else { throw KelvinError.invalidResponse }; resultState.conversations = value }
        if let links { resultState.links = try links.apply(resultState.links, optional: true) }
        if let deletedMemory { resultState.deletedMemory = try deletedMemory.apply(resultState.deletedMemory, optional: true) }
        return KelvinCloudSnapshot(state: resultState, preferences: preferences ?? before.preferences)
    }
    static func merge(base: KelvinCloudSnapshot, local: KelvinCloudSnapshot, remote: KelvinCloudSnapshot) throws -> KelvinCloudSnapshot {
        guard base.version == 1, local.version == 1, remote.version == 1 else { throw KelvinError.invalidResponse }
        var resultState = base.state
        guard let workspaces = try KelvinCollectionDelta<Workspace>.merge(base.workspaces, local.workspaces, remote.workspaces),
              let records = try KelvinCollectionDelta<MemoryRecord>.merge(base.records, local.records, remote.records),
              let conversations = try KelvinCollectionDelta<Conversation>.merge(base.conversations, local.conversations, remote.conversations) else { throw KelvinSyncConflict.overlap }
        resultState.workspaces = workspaces; resultState.records = records; resultState.conversations = conversations
        resultState.links = try KelvinCollectionDelta<MemoryLink>.merge(base.links, local.links, remote.links)
        resultState.deletedMemory = try KelvinCollectionDelta<MemoryDeletion>.merge(base.deletedMemory, local.deletedMemory, remote.deletedMemory)
        // Cross-record dependencies (deletions, branches, links) can make an otherwise disjoint merge unsafe.
        // Leave those merges to explicit resolution rather than temporarily installing an invalid graph.
        guard local.deletedMemory == base.deletedMemory, remote.deletedMemory == base.deletedMemory,
              local.conversations.filter({ $0.deletedAt != nil }) == base.conversations.filter({ $0.deletedAt != nil }),
              remote.conversations.filter({ $0.deletedAt != nil }) == base.conversations.filter({ $0.deletedAt != nil }),
              local.workspaces == base.workspaces, remote.workspaces == base.workspaces,
              local.links == base.links, remote.links == base.links else { throw KelvinSyncConflict.overlap }
        let prefs: KelvinPreferences
        if local.preferences == remote.preferences || remote.preferences == base.preferences { prefs = local.preferences }
        else if local.preferences == base.preferences { prefs = remote.preferences }
        else { throw KelvinSyncConflict.overlap }
        return KelvinCloudSnapshot(state: resultState, preferences: prefs)
    }
}
struct KelvinDeltaUpload: Encodable { let revision: String; let delta: KelvinCloudDelta }
struct KelvinDeltaResponse: Decodable {
    let revision: String; let baseRevision: String?; let delta: KelvinCloudDelta?; let snapshot: KelvinCloudSnapshot?; let unchanged: Bool?
}


// A persisted base is usable only for the exact acknowledged revision and digest.
// Mismatches (including an interrupted checkpoint write) fall back to full fetch.
struct KelvinCloudCheckpoint: Codable, Sendable {
    let marker: KelvinSyncMarker
    let snapshot: KelvinCloudSnapshot
    func matches(_ expected: KelvinSyncMarker) throws -> Bool {
        guard marker == expected, snapshot.version == 1, !snapshot.conversations.contains(where: { $0.localOnly == true }) else { return false }
        return try kelvinDigest(kelvinCanonical(snapshot)) == expected.digest
    }
}
private struct KelvinFullSnapshotUpload: Encodable { let revision: String; let snapshot: KelvinCloudSnapshot }
enum KelvinCloudCodec {
    // These non-isolated async helpers keep large JSON work off the UI actor.
    static func digest(_ snapshot: KelvinCloudSnapshot) async throws -> String {
        try Task.checkCancellation()
        return try kelvinDigest(kelvinCanonical(snapshot))
    }
    static func encodeCheckpoint(_ value: KelvinCloudCheckpoint) async throws -> Data {
        try Task.checkCancellation()
        return try kelvinCanonical(value)
    }
    static func decodeCheckpoint(_ data: Data, marker: KelvinSyncMarker) async throws -> KelvinCloudSnapshot? {
        try Task.checkCancellation()
        let envelope = try JSONDecoder().decode(KelvinCloudCheckpoint.self, from: data)
        return try envelope.matches(marker) ? envelope.snapshot : nil
    }
    static func encodeUpload(_ snapshot: KelvinCloudSnapshot, remote: KelvinRemoteSnapshot) async throws -> (full: Data, patch: Data?) {
        try Task.checkCancellation()
        let full = try kelvinCanonical(KelvinFullSnapshotUpload(revision: remote.revision, snapshot: snapshot))
        guard let previous = remote.snapshot, remote.revision != "0" else { return (full, nil) }
        let patch = try kelvinCanonical(KelvinDeltaUpload(revision: remote.revision, delta: KelvinCloudDelta(from: previous, to: snapshot)))
        return (full, patch.count < full.count ? patch : nil)
    }
    static func merge(base: KelvinCloudSnapshot, local: KelvinCloudSnapshot, remote: KelvinCloudSnapshot) async throws -> KelvinCloudSnapshot {
        try Task.checkCancellation()
        return try KelvinCloudDelta.merge(base: base, local: local, remote: remote)
    }
}
