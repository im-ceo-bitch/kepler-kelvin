import Foundation
struct KelvinCloudError: LocalizedError { let code: String; let status: Int; var errorDescription: String? { code } }
struct KelvinAccount { let id = UUID().uuidString }
struct KelvinSession { let account = KelvinAccount(); let token = "fixture"; let isLocal = false }
struct FixtureCipher: DataCipher { func seal(_ data: Data) throws -> Data { data }; func open(_ data: Data) throws -> Data { data } }
struct AppleVault { func memoryCipher(existingStore: Bool) throws -> FixtureCipher { FixtureCipher() } }
enum KelvinAttachments { static let legacyMemory = URL(fileURLWithPath:"/nonexistent-fixture") }
final class KelvinMarkdownCache { static let shared = KelvinMarkdownCache(); func clear() {} }
func kelvinCanonical<T: Encodable>(_ value:T) throws -> Data { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]; return try e.encode(value) }
func kelvinDigest(_ data: Data) -> String { data.base64EncodedString() } // deterministic test-only digest
@MainActor enum KelvinCloudAPI {
    struct Upload: Encodable { let revision:String; let snapshot:KelvinCloudSnapshot }
    static var responses: [(String,String,Data?,Error?)] = []
    static var uploads: [Data] = []
    static func request<R:Decodable>(_ path:String, method:String="GET", token:String?=nil, data:Data?=nil, revision:String?=nil) async throws -> R {
        precondition(!responses.isEmpty,"Unexpected request \(method) \(path)")
        let next = responses.removeFirst(); precondition(next.0 == path && next.1 == method,"Unexpected route \(method) \(path)")
        if let data { uploads.append(data) }; if let error = next.3 { throw error }
        return try JSONDecoder().decode(R.self,from:next.2!)
    }
    static func enqueue(_ path:String, _ method:String="GET", _ value: some Encodable) throws { responses.append((path,method,try kelvinCanonical(value),nil)) }
    static func fail(_ path:String, _ method:String="GET", _ status:Int) { responses.append((path,method,nil,KelvinCloudError(code:status==409 ? "SYNC_CONFLICT":"FAIL",status:status))) }
}
@MainActor final class AppState {
    let session = KelvinSession(); let store: MemoryStore?; var busy=false, sessionExpired=false, cloudConflict=false, passOfflineMode=false, initialRestoreComplete=false
    var cloudStatus="", workspace:UUID?, cloudBaseline:(revision:String,snapshot:KelvinCloudSnapshot)?
    var markerKey:String { "test.cloud." + session.account.id }; var pending=false
    init(_ store:MemoryStore){self.store=store}
    enum Kind {case memorySync}
    func beginOperation(_ kind:Kind)->UUID? {guard !busy else{return nil};busy=true;return UUID()}
    func endOperation(_ id:UUID){busy=false}
    func requestSync(_ kind:Kind){pending=true}
    func requireInteractiveSession() throws {try Task.checkCancellation();if sessionExpired {throw KelvinError.denied}}
    func reloadSelection(_ store:MemoryStore) async {workspace=await store.workspaces().first?.id}
}
struct FixtureResponse: Encodable { let revision:String; var snapshot:KelvinCloudSnapshot?=nil; var unchanged:Bool?=nil; var baseRevision:String?=nil; var delta:KelvinCloudDelta?=nil }
@main struct FlowCheck {
    @MainActor static func main() async throws {
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true);defer{try? FileManager.default.removeItem(at:dir)}
        let store=try MemoryStore(file:dir.appendingPathComponent("db"),cipher:FixtureCipher()), state=AppState(store);defer{UserDefaults.standard.removeObject(forKey:state.markerKey);UserDefaults.standard.removeObject(forKey:"kelvin.preferences."+state.session.account.id)}
        let w=Workspace(name:"Personal"), a=Conversation(workspaceID:w.id,title:"A"), b=Conversation(workspaceID:w.id,title:"B")
        let prefs=KelvinPreferences.defaults, base=KelvinCloudSnapshot(state:MemoryState(workspaces:[w],conversations:[a,b]),preferences:prefs), rev1=UUID().uuidString
        try KelvinCloudAPI.enqueue("snapshot","GET",FixtureResponse(revision:rev1,snapshot:base));await state.syncCloud();precondition(state.marker?.revision==rev1 && state.initialRestoreComplete && !state.cloudConflict)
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
        // Concurrent edits of the same conversation are never overwritten.
        var localConflict=edit;localConflict.conversations[0].title="keep me";try await store.restoreCloud(localConflict)
        var remoteConflict=edit;remoteConflict.conversations[0].title="different";let rev5=UUID().uuidString
        try KelvinCloudAPI.enqueue("snapshot/delta","GET",FixtureResponse(revision:rev5,baseRevision:rev4,delta:try KelvinCloudDelta(from:after,to:KelvinCloudSnapshot(state:remoteConflict,preferences:prefs))));await state.syncCloud()
        let actual=await store.cloudState();precondition(state.cloudConflict && state.marker?.revision==rev4 && actual==localConflict && KelvinCloudAPI.responses.isEmpty)
        print("Cloud sync flow: restore, independent merge, lost response, old backend fallback, overlapping edits passed")
    }
}
