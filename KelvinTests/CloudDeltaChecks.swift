import Foundation
@main struct CloudDeltaChecks {
    static func expectFailure(_ body: () throws -> Void) { do { try body(); fatalError("Unexpected success") } catch {} }
    static func main() throws {
        let w = Workspace(name: "Personal"), prefs = KelvinPreferences.defaults
        let a = Conversation(workspaceID: w.id, title: "A"), b = Conversation(workspaceID: w.id, title: "B")
        let base = KelvinCloudSnapshot(state: MemoryState(workspaces: [w], conversations: [a,b]), preferences: prefs)
        var left = base.state; left.conversations[0].title = "A edited"
        var right = base.state; right.conversations[1].title = "B edited"
        let l = KelvinCloudSnapshot(state: left, preferences: prefs), r = KelvinCloudSnapshot(state: right, preferences: prefs)
        let delta = try KelvinCloudDelta(from: base, to: l)
        precondition(delta.conversations?.upserts.count == 1 && delta.conversations?.order == nil && delta.workspaces == nil)
        let roundtrip = try JSONDecoder().decode(KelvinCloudDelta.self, from: JSONEncoder().encode(delta))
        let applied = try roundtrip.apply(to: base); precondition(applied == l)
        let merged = try KelvinCloudDelta.merge(base: base, local: l, remote: r)
        precondition(merged.conversations.map(\.title) == ["A edited", "B edited"])
        right.conversations[0].title = "conflict"
        expectFailure { _ = try KelvinCloudDelta.merge(base: base, local: l, remote: KelvinCloudSnapshot(state: right, preferences: prefs)) }
        var reordered = base.state; reordered.conversations.reverse(); reordered.links = []
        let changed = KelvinCloudSnapshot(state: reordered, preferences: prefs)
        let orderDelta = try KelvinCloudDelta(from: base, to: changed)
        precondition(orderDelta.conversations?.order == [b.id,a.id]); let orderApplied = try orderDelta.apply(to: base); precondition(orderApplied == changed)
        let reverse = try KelvinCloudDelta(from: changed, to: base); let reverseApplied = try reverse.apply(to: changed); precondition(reverseApplied == base)
        expectFailure { _ = try KelvinCollectionDelta<Conversation>(upserts:[a,a],removed:[],order:nil,absent:nil).apply(base.conversations) }
        expectFailure { _ = try KelvinCollectionDelta<Conversation>(upserts:[],removed:[],order:[b.id,b.id],absent:nil).apply(base.conversations) }
        expectFailure { _ = try KelvinCollectionDelta<Conversation>(upserts:[],removed:[UUID()],order:nil,absent:nil).apply(base.conversations) }
        var removed = base.state; removed.conversations[0].title = ""; removed.conversations[0].deletedAt = Date()
        expectFailure { _ = try KelvinCloudDelta.merge(base: base, local: l, remote: KelvinCloudSnapshot(state: removed, preferences: prefs)) }
        var appended = base.state; let c = Conversation(workspaceID:w.id,title:"C"); appended.conversations.append(c)
        let added = try KelvinCloudDelta.merge(base:base,local:l,remote:KelvinCloudSnapshot(state:appended,preferences:prefs)); precondition(added.conversations.map(\.title) == ["A edited","B","C"])
        let marker = KelvinSyncMarker(revision: UUID().uuidString, digest: try kelvinDigest(kelvinCanonical(base)))
        let checkpoint = KelvinCloudCheckpoint(marker: marker, snapshot: base)
        let accepted = try checkpoint.matches(marker)
        let rejectedRevision = try checkpoint.matches(.init(revision: UUID().uuidString, digest: marker.digest))
        let rejectedDigest = try KelvinCloudCheckpoint(marker: marker, snapshot: l).matches(marker)
        precondition(accepted && !rejectedRevision && !rejectedDigest)
        print("Cloud delta: roundtrip, independent merge, conflicts, ordering, optional fields, malformed patches and tombstone conflict passed")
    }
}
