import SwiftUI
import DesktopCore

@MainActor final class StudioModel: ObservableObject {
    @Published private(set) var pairing: Pairing?
    @Published private(set) var bots:[Agent]=[]
    @Published private(set) var jobs:[Job]=[]
    @Published private(set) var online=false
    @Published private(set) var workerWatching=false
    @Published private(set) var refreshing=false
    @Published private(set) var controlling=false
    @Published var notice=""
    @Published private(set) var localStarting=false
    @Published private(set) var localReady=false
    @Published var webNotice=""
    @Published var webGeneration=UUID()
    @Published var floating=false { didSet { syncPanels() } }
    @Published var details:JobDetails?
    private var hidden:Set<String>=[]
    private var transport:Transport?
    private var polling:Task<Void,Never>?
    private var generation=UUID()
    private let presence=PresencePanels()
    init() { if let stored=PairingVault.load() { pairing=stored; transport=Transport(stored) } }
    func setupLocal(code:String="") async -> Bool {
        guard !localStarting else { return false }
        localStarting=true; defer { localStarting=false }
        let result=await LocalRuntime.run("setup",token:code.isEmpty ? (pairing?.token ?? "") : code)
        guard result.ok, let origin=result.origin, let token=result.token else { notice=result.error ?? "Local Studio not ready"; return false }
        if await connect(origin:origin,token:token) {
            _=await LocalRuntime.run("ack",token:token)
            localReady=true
            return true
        }
        return false
    }
    func startLocalWorker() async {
        guard !localStarting, online, localReady else { return }
        localStarting=true; defer { localStarting=false }
        let result=await LocalRuntime.run("worker")
        notice=result.ok ? "Local worker ready. Only explicitly authorized workflows can start." : (result.error ?? "Worker unavailable")
        await refresh()
    }
    func startPolling() {
        guard polling==nil else { return }
        polling=Task { [weak self] in
            if let self=self, self.pairing != nil { _ = await self.setupLocal() }
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds:12_000_000_000)
            }
        }
    }
    func connect(origin:String,token:String) async -> Bool {
        guard let value=Pairing(origin:origin,token:token.trimmingCharacters(in:.whitespacesAndNewlines)) else { notice="Enter the private HTTPS origin and 64-character Agents pairing code."; return false }
        guard !controlling else { return false }
        let candidate=Transport(value); controlling=true; defer { controlling=false }
        do {
            let snapshot=try await candidate.call(.snapshot,as:Snapshot.self)
            guard snapshot.backend=="openclaw" else { throw TransportError.backend }
            guard PairingVault.save(value) else { notice="Could not save pairing in Keychain."; return false }
            localReady=false; generation=UUID(); refreshing=false; pairing=value; transport=candidate; details=nil; hidden=[]; floating=false; webGeneration=UUID(); webNotice=""
            apply(snapshot); notice=""; return true
        } catch { notice=error.localizedDescription; return false }
    }
    func forget() {
        guard !controlling else { return }
        guard PairingVault.remove() else { notice="Could not remove pairing from Keychain."; return }
        localReady=false; generation=UUID(); pairing=nil; transport=nil; online=false; workerWatching=false; refreshing=false; floating=false; bots=[]; jobs=[]; details=nil; hidden=[]; webGeneration=UUID(); webNotice=""; notice="Pairing forgotten on this Mac. Server jobs may still be running."
    }
    private func apply(_ snapshot:Snapshot) {
        bots=snapshot.bots; jobs=snapshot.jobs; workerWatching=snapshot.workerWatching; online=true; syncPanels()
    }
    func refresh() async {
        guard let transport, !refreshing, !controlling else { return }
        let current=generation; refreshing=true
        defer { if current==generation { refreshing=false } }
        do {
            let snapshot=try await transport.call(.snapshot,as:Snapshot.self)
            guard current==generation else { return }
            guard snapshot.backend=="openclaw" else { throw TransportError.backend }
            apply(snapshot)
        } catch {
            guard current==generation else { return }
            online=false; workerWatching=false; syncPanels(); notice=error.localizedDescription
        }
    }
    func report(_ id:String) async {
        guard let transport, online, !controlling else { return }
        let current=generation; controlling=true; defer { controlling=false }
        do { let result=try await transport.call(.details,id:id,as:JobDetails.self); if current==generation { details=result } }
        catch { notice=error.localizedDescription }
    }
    func control(_ op:DesktopCore.Operation,job:Job) async {
        guard let transport, online, !controlling, !refreshing,
              (op == .start && job.canStart && workerWatching) || (op == .pause && job.canControl && !job.paused) || (op == .stop && job.canControl) else { return }
        struct Receipt:Decodable { let ok:Bool; let job:Job }
        controlling=true
        do {
            let receipt=try await transport.call(op,id:job.id,as:Receipt.self)
            guard receipt.ok else { throw TransportError.response }
            if let i=jobs.firstIndex(where:{$0.id==job.id}) { jobs[i]=receipt.job }
            notice="Request accepted. The worker must process it; not yet a completion receipt."
        } catch { notice="\(error.localizedDescription) No automatic retry." }
        controlling=false; await refresh()
    }
    func revealAll() { hidden=[]; floating=true; syncPanels() }
    private func syncPanels() {
        let ordered=bots.sorted { a,b in if a.busy != b.busy { return a.busy }; return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending }
        presence.update(agents:ordered,online:online,enabled:floating,hidden:hidden,onHide:{ [weak self] id in self?.hidden.insert(id); self?.syncPanels() })
    }
}
