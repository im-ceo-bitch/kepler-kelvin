// From the repository root, in a shell with brace expansion:
// swiftc -swift-version 5 -I Kelvin/Sources/CSQLite Kelvin/Core/{Domain,Provider,MemoryPackage,ExecutionDomain}.swift Kelvin/Sources/KelvinEngine/{Store,EncryptedMemoryDatabase}.swift KelvinTests/ActivityDraftChecks.swift -o /tmp/kelvin-draft-checks && /tmp/kelvin-draft-checks
import Foundation

// Only the fixture knows the contents of its randomly issued handles. This
// tests that all persistence goes through DataCipher, not cryptography.
private final class DraftFixtureCipher: DataCipher, @unchecked Sendable {
    private let lock = NSLock()
    private var payloads: [Data: Data] = [:]
    private var rejectNextSeal = false
    func failNextWrite() {
        lock.lock(); defer { lock.unlock() }
        rejectNextSeal = true
    }
    func seal(_ data: Data) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        if rejectNextSeal { rejectNextSeal = false; throw KelvinError.denied }
        let token = Data(UUID().uuidString.utf8)
        payloads[token] = data
        return token
    }
    func open(_ data: Data) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        guard let bytes = payloads[data] else { throw KelvinError.denied }
        return bytes
    }
}

@main struct ActivityDraftChecks {
    private static func reject(_ expected: KelvinError, _ body: () async throws -> Void) async throws {
        do { try await body(); fatalError("Expected failure: \(expected)") }
        catch let error as KelvinError { precondition(error == expected) }
    }

    static func main() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appendingPathComponent("memory-v1.enc")
        let cipher = DraftFixtureCipher()
        let store = try MemoryStore(file: file, cipher: cipher)
        let a = try await store.createWorkspace("A")
        let b = try await store.createWorkspace("B")
        let original = await store.cloudState()
        let id = UUID()
        let draft = try await store.saveActivityDraft(id: id, workspace: a.id, text: "Private draft A",
                                                      isPriority: true, expectedRevision: nil)
        let ordinary = try await store.saveActivityDraft(id: UUID(), workspace: a.id, text: "More recent",
                                                         isPriority: false, expectedRevision: nil)
        let before = try await store.activityDrafts(workspace: a.id)
        precondition(before == [draft, ordinary])
        let other = try await store.activityDrafts(workspace: b.id)
        precondition(other.isEmpty)
        try await reject(.wrongWorkspace) { _ = try await store.activityDrafts(workspace: UUID()) }
        try await reject(.busy) {
            try await store.deleteActivityDraft(id: id, workspace: b.id, expectedRevision: draft.revision)
        }
        try await reject(.busy) {
            _ = try await store.saveActivityDraft(id: id, workspace: a.id, text: "Duplicate",
                                                   isPriority: false, expectedRevision: nil)
        }
        let reopened = try MemoryStore(file: file, cipher: cipher)
        let persisted = try await reopened.activityDrafts(workspace: a.id)
        precondition(persisted == before)
        let edit = try await reopened.saveActivityDraft(id: id, workspace: a.id, text: "Revised",
                                                        isPriority: true, expectedRevision: draft.revision)
        precondition(edit.id == id && edit.revision != draft.revision)
        try await reject(.busy) {
            _ = try await store.saveActivityDraft(id: id, workspace: a.id, text: "Stale",
                                                   isPriority: false, expectedRevision: draft.revision)
        }
        try await reject(.busy) {
            try await store.deleteActivityDraft(id: id, workspace: a.id, expectedRevision: draft.revision)
        }
        cipher.failNextWrite()
        try await reject(.denied) {
            try await store.deleteActivityDraft(id: id, workspace: a.id, expectedRevision: edit.revision)
        }
        let preserved = try await store.activityDrafts(workspace: a.id)
        precondition(preserved == [edit, ordinary])
        try await store.deleteActivityDraft(id: id, workspace: a.id, expectedRevision: edit.revision)
        try await reject(.busy) {
            _ = try await reopened.saveActivityDraft(id: id, workspace: a.id, text: "Resurrect",
                                                      isPriority: false, expectedRevision: edit.revision)
        }
        let afterDelete = try await reopened.activityDrafts(workspace: a.id)
        precondition(afterDelete == [ordinary])

        for text in [" \r\n ", String(repeating: "🙂", count: 2001), "x" + String(repeating: "\u{0301}", count: 40000)] {
            try await reject(.invalidInput) {
                _ = try await store.saveActivityDraft(id: UUID(), workspace: a.id, text: text,
                                                       isPriority: false, expectedRevision: nil)
            }
        }
        let maxText = String(repeating: "🙂", count: 2000)
        for i in 0..<100 {
            try await store.saveActivityDraft(id: UUID(), workspace: b.id, text: i == 0 ? maxText : "Draft \(i)",
                                              isPriority: false, expectedRevision: nil)
        }
        try await reject(.budgetExceeded) {
            _ = try await store.saveActivityDraft(id: UUID(), workspace: b.id, text: "Too many",
                                                   isPriority: false, expectedRevision: nil)
        }
        let cloud = await store.cloudState()
        precondition(cloud == original)
        let sidecar = file.appendingPathExtension("activity-drafts-v1")
        let aURL = sidecar.appendingPathComponent(a.id.uuidString)
        let bURL = sidecar.appendingPathComponent(b.id.uuidString)
        let sealed = try Data(contentsOf: aURL)
        precondition(sealed.range(of: Data(ordinary.text.utf8)) == nil)
        let swapped = try Data(contentsOf: bURL)
        try swapped.write(to: aURL)
        try await reject(.invalidResponse) { _ = try await store.activityDrafts(workspace: a.id) }
        let damaged = Data("bad handle".utf8)
        try damaged.write(to: aURL)
        try await reject(.denied) {
            _ = try await store.saveActivityDraft(id: UUID(), workspace: a.id, text: "Keep original",
                                                   isPriority: false, expectedRevision: nil)
        }
        let unchanged = try Data(contentsOf: aURL)
        precondition(unchanged == damaged)
        try sealed.write(to: aURL)

        // Same workspace UUID after explicit recovery, different account folder.
        let recovery = folder.appendingPathComponent("backup")
        try await store.exportLocalRecovery(to: recovery)
        let restored = try MemoryStore(file: folder.appendingPathComponent("other.enc"), cipher: cipher)
        try await restored.restoreLocalRecovery(from: recovery)
        let restoredDrafts = try await restored.activityDrafts(workspace: a.id)
        precondition(restoredDrafts.isEmpty)
        print("Activity drafts: persistence, isolation, revisions, quotas and recovery boundaries passed")
    }
}
