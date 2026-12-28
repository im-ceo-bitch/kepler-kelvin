import Foundation
struct KelvinCloudError: LocalizedError { let code: String; let status: Int; var errorDescription: String? { code } }
struct KelvinAccount { let id = UUID().uuidString }
struct KelvinSession { let account = KelvinAccount(); let token = "fixture"; let isLocal = false }
struct FixtureCipher: DataCipher { func seal(_ data: Data) throws -> Data { data }; func open(_ data: Data) throws -> Data { data } }
struct AppleVault { func memoryCipher(existingStore: Bool) throws -> FixtureCipher { FixtureCipher() } }
enum KelvinAttachments { static let legacyMemory = URL(fileURLWithPath:"/nonexistent-fixture") }
// The portable sync harness records invalidation of both UI-only caches.
final class KelvinMarkdownCache {
    static let shared = KelvinMarkdownCache()
    private(set) var resets = 0
    func clear() { resets += 1 }
}
final class KelvinThumbnailCache {
    static let shared = KelvinThumbnailCache()
    private(set) var resets = 0
    func clear() { resets += 1 }
}
enum KelvinDiagnostics { static func operationFailed() {} }
enum KelvinBootstrapPhase { case idle, opening, restoring, retryRequired, ready }
@MainActor enum KelvinCloudAPI {
    struct Upload: Encodable { let revision:String; let snapshot:KelvinCloudSnapshot }
    static var responses: [(String,String,Data?,Error?)] = []
    static var uploads: [Data] = []
    static var beforeResponse: ((String, String) async throws -> Void)?
    static func request<R:Decodable>(_ path:String, method:String="GET", token:String?=nil, data:Data?=nil, revision:String?=nil) async throws -> R {
        precondition(!responses.isEmpty,"Unexpected request \(method) \(path)")
        let next = responses.removeFirst(); precondition(next.0 == path && next.1 == method,"Unexpected route \(method) \(path)")
        if let data { uploads.append(data) }
        if let beforeResponse { try await beforeResponse(path, method) }
        if let error = next.3 { throw error }
        return try JSONDecoder().decode(R.self,from:next.2!)
    }
    static func enqueue(_ path:String, _ method:String="GET", _ value: some Encodable) throws { responses.append((path,method,try kelvinCanonical(value),nil)) }
    static func fail(_ path:String, _ method:String="GET", _ status:Int) { responses.append((path,method,nil,KelvinCloudError(code:status==409 ? "SYNC_CONFLICT":"FAIL",status:status))) }
}
@MainActor final class AppState {
    let session = KelvinSession(); let store: MemoryStore?; let vault = AppleVault()
    var sessionExpired=false, cloudConflict=false, passOfflineMode=false, initialRestoreComplete=false
    var cloudStatus="", workspace:UUID?, cloudBaseline:(revision:String,snapshot:KelvinCloudSnapshot)?
    var cloudSelectionNeedsReload=false
    var markerKey:String { "test.cloud." + session.account.id }; var pending=false
    var bootstrapPhase: KelvinBootstrapPhase = .idle
    private var ledger = KelvinOperationLedger()
    var busy: Bool { ledger.activeCount != 0 }
    var memorySyncBusy: Bool { ledger.syncKind == .memorySync || ledger.activeKind == .memorySync }
    init(_ store:MemoryStore){self.store=store}
    func beginOperation(_ kind:KelvinOperationKind)->KelvinOperationLease? { ledger.begin(kind) }
    func endOperation(_ id:KelvinOperationLease){ precondition(ledger.end(id)) }
    func requestSync(_ kind:KelvinOperationKind){pending=true;ledger.request(kind)}
    func runSync(_ kind: KelvinOperationKind, work: @escaping @MainActor (KelvinOperationLease) async -> KelvinSyncOutcome) async {
        guard let flight = ledger.beginSync(kind) else { requestSync(kind); return }
        let outcome = await work(flight)
        precondition(ledger.endSync(flight))
        if outcome == .retry || outcome == .deferred { requestSync(kind) }
    }
    func beginSyncCommit(_ flight: KelvinOperationLease) throws -> KelvinOperationLease {
        try requireSyncFlight(flight)
        guard let lease = ledger.beginCommit(flight) else { throw KelvinSyncDeferred.foreground }
        return lease
    }
    func requireSyncFlight(_ flight: KelvinOperationLease) throws {
        try requireInteractiveSession()
        guard ledger.ownsSync(flight), !passOfflineMode else { throw CancellationError() }
    }
    func requireInteractiveSession() throws {try Task.checkCancellation();if sessionExpired {throw KelvinError.denied}}
    @discardableResult func reloadSelection(_ store:MemoryStore) async -> Bool {workspace=await store.workspaces().first?.id; return true}
    var retired: Bool { false }
    func pauseSyncForExclusiveOperation() async -> Bool { true }
    func resumeAfterExclusiveOperation() {}
}
struct FixtureResponse: Encodable { let revision:String; var snapshot:KelvinCloudSnapshot?=nil; var unchanged:Bool?=nil; var baseRevision:String?=nil; var delta:KelvinCloudDelta?=nil }
@main struct FlowCheck {
    @MainActor static func main() async throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer{try? FileManager.default.removeItem(at:dir)}
        let store=try MemoryStore(file:dir.appendingPathComponent("db"),cipher:FixtureCipher()), state=AppState(store);defer{UserDefaults.standard.removeObject(forKey:state.markerKey);UserDefaults.standard.removeObject(forKey:"kelvin.preferences."+state.session.account.id)}
        let w=Workspace(name:"Personal"), a=Conversation(workspaceID:w.id,title:"A"), b=Conversation(workspaceID:w.id,title:"B")
        let prefs=KelvinPreferences.defaults, base=KelvinCloudSnapshot(state:MemoryState(workspaces:[w],conversations:[a,b]),preferences:prefs), rev1=UUID().uuidString
        try KelvinCloudAPI.enqueue("snapshot","GET",FixtureResponse(revision:rev1,snapshot:base));await state.syncCloud();precondition(state.marker?.revision==rev1 && state.initialRestoreComplete && !state.cloudConflict)
        // Simulate a process restart: only the encrypted sidecar + marker survive.
        state.cloudBaseline = nil
        let checkpoint = try await store.loadCloudCheckpoint(); precondition(checkpoint != nil)
        var l=base.state;l.conversations[0].title="local edit";try await store.restoreCloud(l)
        var r=base.state;r.conversations[1].title="remote edit";let remote=KelvinCloudSnapshot(state:r,preferences:prefs), rev2=UUID().uuidString,rev3=UUID().uuidString
        let remoteDelta=try KelvinCloudDelta(from:base,to:remote)
        try KelvinCloudAPI.enqueue("snapshot/delta","GET",FixtureResponse(revision:rev2,baseRevision:rev1,delta:remoteDelta));try KelvinCloudAPI.enqueue("snapshot/delta","PUT",FixtureResponse(revision:rev3));await state.syncCloud()
        let merged=await store.cloudState();precondition(merged.conversations.map(\.title)==["local edit","remote edit"] && state.marker?.revision==rev3 && !state.cloudConflict)
        // Lost response: server committed but client saw a failure. A later GET acknowledges without duplicate writes.
        var edit=merged;edit.conversations[0].title="another local edit";try await store.restoreCloud(edit)
        try KelvinCloudAPI.enqueue("snapshot/delta","GET",FixtureResponse(revision:rev3,unchanged:true));KelvinCloudAPI.fail("snapshot/delta","PUT",503);await state.syncCloud();precondition(state.marker?.revision==rev3)
        let rev4=UUID().uuidString, before=KelvinCloudSnapshot(state:merged,preferences:prefs), after=KelvinCloudSnapshot(state:edit,preferences:prefs)
        try KelvinCloudAPI.enqueue("snapshot/delta","GET",FixtureResponse(revision:rev4,baseRevision:rev3,delta:try KelvinCloudDelta(from:before,to:after)));await state.syncCloud();precondition(state.marker?.revision==rev4 && !state.cloudConflict)
        // Old backend fallback, unchanged revision.
        KelvinCloudAPI.fail("snapshot/delta","GET",404);try KelvinCloudAPI.enqueue("snapshot","GET",FixtureResponse(revision:rev4,unchanged:true));await state.syncCloud();precondition(state.marker?.revision==rev4)
        // An inconsistent delta is never installed; fetch a full authoritative copy.
        let badDelta = try KelvinCloudDelta(from:after,to:after)
        try KelvinCloudAPI.enqueue("snapshot/delta","GET",FixtureResponse(revision:UUID().uuidString,baseRevision:UUID().uuidString,delta:badDelta))
        try KelvinCloudAPI.enqueue("snapshot","GET",FixtureResponse(revision:rev4,snapshot:after))
        await state.syncCloud();precondition(state.marker?.revision==rev4 && !state.cloudConflict)
        // A foreground mutation during an ordinary upload is allowed. The ack
        // must describe exactly the sent snapshot, not the newer local state.
        var sent=edit; sent.conversations[0].title="sent before foreground edit"
        var newer=sent; newer.conversations[0].title="edited during upload"
        try await store.restoreCloud(sent)
        let racedRevision=UUID().uuidString
        try KelvinCloudAPI.enqueue("snapshot/delta","GET",FixtureResponse(revision:rev4,unchanged:true))
        try KelvinCloudAPI.enqueue("snapshot/delta","PUT",FixtureResponse(revision:racedRevision))
        KelvinCloudAPI.beforeResponse = { _, method in
            if method == "PUT" {
                precondition(!state.busy && state.memorySyncBusy)
                let foreground = state.beginOperation(.conversation)!
                try await store.restoreCloud(newer)
                state.endOperation(foreground)
            }
        }
        state.pending=false;await state.syncCloud();KelvinCloudAPI.beforeResponse=nil
        let duringUpload=await store.cloudState()
        let sentDigest=try kelvinDigest(kelvinCanonical(KelvinCloudSnapshot(state:sent,preferences:prefs)))
        precondition(duringUpload==newer && state.marker?.revision==racedRevision && state.marker?.digest==sentDigest && state.pending)
        // The next fetch uploads the newer local version instead of losing it.
        let caughtUpRevision=UUID().uuidString
        try KelvinCloudAPI.enqueue("snapshot/delta","GET",FixtureResponse(revision:racedRevision,unchanged:true))
        try KelvinCloudAPI.enqueue("snapshot/delta","PUT",FixtureResponse(revision:caughtUpRevision))
        await state.syncCloud();precondition(state.marker?.revision==caughtUpRevision)
        // A stale actor-side expected snapshot cannot replace newer data.
        do { try await store.restoreCloud(base.state,ifCurrent:sent);fatalError("stale restore accepted") }
        catch KelvinError.denied {}
        let guarded=await store.cloudState();precondition(guarded==newer)
        // Concurrent edits of the same conversation are never overwritten.
        var localConflict=newer;localConflict.conversations[0].title="keep me";try await store.restoreCloud(localConflict)
        var remoteConflict=newer;remoteConflict.conversations[0].title="different";let rev5=UUID().uuidString
        let caughtUp=KelvinCloudSnapshot(state:newer,preferences:prefs)
        try KelvinCloudAPI.enqueue("snapshot/delta","GET",FixtureResponse(revision:rev5,baseRevision:caughtUpRevision,delta:try KelvinCloudDelta(from:caughtUp,to:KelvinCloudSnapshot(state:remoteConflict,preferences:prefs))));await state.syncCloud()
        let actual=await store.cloudState();precondition(state.cloudConflict && state.marker?.revision==caughtUpRevision && actual==localConflict && KelvinCloudAPI.responses.isEmpty)
        // A previously acknowledged remote that disappears must not cause silent recreation.
        state.cloudConflict=false
        try KelvinCloudAPI.enqueue("snapshot/delta","GET",FixtureResponse(revision:"0"))
        await state.syncCloud()
        let afterMissing=await store.cloudState()
        precondition(state.cloudConflict && state.marker?.revision==caughtUpRevision && afterMissing==localConflict && KelvinCloudAPI.responses.isEmpty)
        precondition(KelvinThumbnailCache.shared.resets == KelvinMarkdownCache.shared.resets)
        print("Cloud sync flow: restore, encrypted-base reuse, independent merge, lost response, old backend fallback, foreground upload race, stale commit rejection, overlapping edits passed")
    }
}
