import Foundation

@main struct KelvinIDTransferChecks {
    static func check(_ condition: Bool) { precondition(condition) }
    static func expectFailure(_ action: () throws -> Void) {
        do { try action(); fatalError("Unexpected success") } catch { }
    }
    static func main() throws {
        let source = UUID(), target = UUID(), third = UUID()
        let item = try VaultItem(workspace: source, kind: .password, title: "Google", username: "fixture", secret: "synthetic-fixture-1")
        let note = try VaultItem(workspace: source, kind: .secureNote, title: "Private note", username: "", secret: "synthetic-fixture-2")
        let local = try VaultItem(workspace: target, kind: .apiKey, title: "Existing", username: "", secret: "existing-fixture")
        let archive = KelvinWalletPayload(items: [item, note])
        let initial = VaultCloudSnapshot(items: [local], deleted: [])
        let restored = try archive.merging(into: initial, workspaces: [target], fallback: target)
        precondition(restored.items.count == 3)
        precondition(restored.items.allSatisfy { $0.workspaceID == target })
        precondition(restored.items.contains { $0.id == item.id && $0.secret == item.secret })
        check(try archive.merging(into: restored, workspaces: [target], fallback: target) == restored)
        let mapped = try archive.merging(into: initial, workspaces: [source, target], fallback: target)
        precondition(mapped.items.first { $0.id == item.id }?.workspaceID == source)
        let tombstone = VaultCloudID(workspaceID: third, id: item.id)
        let deleted = try archive.merging(into: .init(items: [local], deleted: [tombstone]), workspaces: [target], fallback: target)
        precondition(deleted.items.count == 2 && deleted.deleted == [tombstone])
        expectFailure { _ = try archive.merging(into: initial, workspaces: [], fallback: target) }
        expectFailure { _ = try KelvinWalletPayload(items: [item, item]).checked() }
        // A different record with the same ID must never replace an existing secret.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as! [String: Any]
        json["secret"] = "conflicting-fixture"
        let conflicting = try JSONDecoder().decode(VaultItem.self, from: JSONSerialization.data(withJSONObject: json))
        expectFailure { _ = try KelvinWalletPayload(items: [conflicting]).merging(into: restored, workspaces: [target], fallback: target) }
        let serialized = try JSONEncoder().encode(archive)
        let roundtrip = try JSONDecoder().decode(KelvinWalletPayload.self, from: serialized).checked()
        precondition(roundtrip.count == 2)
        precondition(!String(decoding: serialized, as: UTF8.self).contains("\"bytes\""))
        let one = UUID().uuidString, two = UUID().uuidString
        let a = KelvinFileRef(digest: String(repeating: "a", count: 43), parts: 1)
        let b = KelvinFileRef(digest: String(repeating: "b", count: 43), parts: 2)
        let c = KelvinFileRef(digest: String(repeating: "c", count: 43), parts: 3)
        let empty = KelvinFileIndex()
        let base = KelvinFileIndex(files: [one: a])
        let left = KelvinFileIndex(files: [one: b])
        let right = KelvinFileIndex(files: [one: c])
        let independent = KelvinFileIndex(files: [two: c])
        check(try KelvinFileIndex.merge(local: base, remote: empty, baseline: nil) == base)
        check(try KelvinFileIndex.merge(local: empty, remote: base, baseline: nil) == base)
        check(try KelvinFileIndex.merge(local: base, remote: independent, baseline: nil).files.count == 2)
        check(try KelvinFileIndex.merge(local: left, remote: base, baseline: base) == left)
        check(try KelvinFileIndex.merge(local: base, remote: right, baseline: base) == right)
        expectFailure { _ = try KelvinFileIndex.merge(local: left, remote: right, baseline: base) }
        expectFailure { _ = try KelvinFileIndex.merge(local: left, remote: right, baseline: nil) }
        let tomb = KelvinFileIndex(deleted: [one])
        check(try KelvinFileIndex.merge(local: tomb, remote: base, baseline: base) == tomb)
        check(try KelvinFileIndex.merge(local: base, remote: tomb, baseline: base) == tomb)
        check(try KelvinFileIndex.merge(local: empty, remote: tomb, baseline: nil) == tomb)
        expectFailure { _ = try KelvinFileIndex.merge(local: left, remote: tomb, baseline: base) }
        expectFailure { _ = try KelvinFileIndex.merge(local: tomb, remote: right, baseline: base) }
        expectFailure { _ = try KelvinFileIndex.merge(local: base, remote: tomb, baseline: nil) }
        expectFailure { _ = try KelvinFileIndex(files: [one: a], deleted: [one]).checked() }
        expectFailure { _ = try KelvinFileIndex(files: ["not-uuid": a]).checked() }
        expectFailure { _ = try KelvinFileIndex(files: [one: .init(digest: "bad", parts: 1)]).checked() }
        expectFailure { _ = try KelvinFileIndex(files: [one: .init(digest: a.digest, parts: 11)]).checked() }
        print("28 portable wallet and file-index checks passed")
    }
}
