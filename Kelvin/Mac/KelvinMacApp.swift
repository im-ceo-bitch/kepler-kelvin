import SwiftUI
import AppKit
import Security
import CryptoKit
import Darwin

// The Mac receives an independent, device-scoped credential, not the iPhone's session.
private enum MacWorkspaceKeychain {
    private static let service = "ac.kelvin.workspace.v1"
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: account, kSecAttrSynchronizable as String: false]
    }
    static func read(_ account: String) throws -> Data? {
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let result = SecItemCopyMatching(q as CFDictionary, &value)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = value as? Data else { throw WorkspaceConnectionError.invalid }
        return data
    }
    static func save(_ data: Data, account: String) throws {
        let q = query(account)
        let result = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if result == errSecItemNotFound {
            var item = q
            item[kSecValueData as String] = data
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw WorkspaceConnectionError.invalid }
        } else if result != errSecSuccess { throw WorkspaceConnectionError.invalid }
    }
    static func remove(_ account: String) throws {
        let result = SecItemDelete(query(account) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw WorkspaceConnectionError.invalid }
    }
}
private struct MacPending: Codable {
    let deviceId: String
    let intent: String
    let kind: String
    let text: String
    let priority: Bool
    var mode: String? = nil
    var engineProtocol: Int? = nil
    var agent: String? = nil
    var providerPreference: String? = nil
    var operatorVersion: Int? = nil
    var submission: WorkspaceSubmission {
        WorkspaceSubmission(deviceId: deviceId, intent: intent, kind: kind, text: text, priority: priority, mode: mode, engineProtocol: engineProtocol, agent: agent, providerPreference: providerPreference, operatorVersion:operatorVersion)
    }
}
private struct EngineClaim: Codable, Sendable {
    let id: String
    let mode: String
    let text: String
    let mayExecute: Bool
    var protocolVersion: Int? = nil
    var agent: String? = nil
    var providerPreference: String? = nil
    var operatorVersion: Int? = nil
}
private struct EngineClaimResponse: Decodable { let claim: EngineClaim?; let deliveredReceipt: String? }
private struct EngineLease: Codable { let lease: String; var protocolVersion:Int? = nil; var operatorVersion:Int? = nil }
private struct EngineResult: Codable, Sendable {
    let id: String
    let receipt: String
    let outcome: String
    let provider: String
    let text: String
}
private struct EngineCompletion: Encodable {
    let lease: String
    let id: String
    let receipt: String
    let outcome: String
    let provider: String
    let text: String
}
private struct EngineAck: Decodable { let ok: Bool; let receipt: String }
private enum KelvinRustBridge {
    static var binary: URL {
        if KelvinZeroRuntime.isDesktop { return KelvinZeroRuntime.engine }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Kelvin/Engine/1.0.0/bin/kelvin-engine")
    }
    static var installed: Bool {
        if KelvinZeroRuntime.isDesktop {return KelvinZeroRuntime.bundled && KelvinZeroRuntime.installedLocation}
        return FileManager.default.isExecutableFile(atPath: binary.path)
    }
    static var operatorInstalled: Bool {
        installed && FileManager.default.fileExists(atPath:binary.deletingLastPathComponent().appendingPathComponent("operator/kelvin_operator.py").path)
    }
    // Preserve the Stage 03 durable receipt and per-task locks when replacing the binary.
    // Do NOT put queue state under a new binary-version directory.
    static func run(_ claim: EngineClaim, device: String) async throws -> EngineResult {
        // No account credentials, lease token or provider credentials are passed to Rust.
        // The task is sent on stdin; the result is the durable receipt, never console logs.
        try await Task.detached(priority:.utility) {
            guard UUID(uuidString:device) != nil, UUID(uuidString:claim.id) != nil, installed else { throw WorkspaceConnectionError.invalid }
            let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Kelvin/Engine/0.3.0/state/").appendingPathComponent(device)
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:root.path)
            let p = Process(); p.executableURL=binary
            p.arguments=["--db",root.appendingPathComponent("queue.sqlite").path,"remote-task"]
            p.environment=["HOME":FileManager.default.homeDirectoryForCurrentUser.path,"PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin","LANG":"en_US.UTF-8"]
            let input=Pipe(), output=Pipe()
            p.standardInput=input; p.standardOutput=output; p.standardError=FileHandle.nullDevice
            let body=try JSONEncoder().encode(claim)
            try p.run()
            let timeout=DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+300,execute:timeout)
            defer { timeout.cancel() }
            try input.fileHandleForWriting.write(contentsOf:body);try input.fileHandleForWriting.close()
            // Drain concurrently with the process; fixed-size result contract plus cap.
            var bytes=Data()
            while let chunk=try output.fileHandleForReading.read(upToCount:8192),!chunk.isEmpty {
                if bytes.count+chunk.count>131072 {p.terminate();throw WorkspaceConnectionError.invalid}
                bytes.append(chunk)
            }
            p.waitUntilExit()
            guard p.terminationStatus==0 else{throw WorkspaceConnectionError.invalid}
            let receipt=try JSONDecoder().decode(EngineResult.self,from:bytes)
            guard receipt.id.lowercased()==claim.id.lowercased(),UUID(uuidString:receipt.receipt) != nil else{throw WorkspaceConnectionError.invalid}
            return receipt
        }.value
    }
    static func markDelivered(_ receipt:String,device:String) async throws {
        try await Task.detached(priority:.utility) {
            guard UUID(uuidString:receipt) != nil,UUID(uuidString:device) != nil,installed else {throw WorkspaceConnectionError.invalid}
            let db=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Kelvin/Engine/0.3.0/state/").appendingPathComponent(device).appendingPathComponent("queue.sqlite")
            // If local review state was removed, a server-confirmed receipt is still terminal.
            guard FileManager.default.fileExists(atPath:db.path) else{return}
            let p=Process();p.executableURL=binary
            p.arguments=["--db",db.path,"ack-delivered",receipt]
            p.environment=["HOME":FileManager.default.homeDirectoryForCurrentUser.path,"PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]
            p.standardInput=FileHandle.nullDevice;p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
            try p.run();p.waitUntilExit()
            guard p.terminationStatus==0 else{throw WorkspaceConnectionError.invalid}
        }.value
    }
    static func step(credential:String,device:String,slot:Int) async throws {
        // Keychain slot exists before claim, survives process exit or a lost HTTP reply.
        let name="engine-slot-\(device)-\(slot)"
        let lease:String
        if let value=try MacWorkspaceKeychain.read(name),let saved=String(data:value,encoding:.utf8) {lease=saved}
        else {
            lease=SymmetricKey(size:.bits256).withUnsafeBytes{Data($0)}.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
            try MacWorkspaceKeychain.save(Data(lease.utf8),account:name)
        }
        let api=WorkspaceAPI(token:credential)
        let response:EngineClaimResponse=try await api.post("device/engine/claim",EngineLease(lease:lease,protocolVersion:2,operatorVersion:KelvinRustBridge.operatorInstalled ? 1 : 0))
        guard let claim=response.claim else{if let receipt=response.deliveredReceipt{try await markDelivered(receipt,device:device)};try MacWorkspaceKeychain.remove(name);return}
        let result=try await run(claim,device:device)
        do {
            let ack:EngineAck=try await api.post("device/engine/complete",EngineCompletion(lease:lease,id:result.id,receipt:result.receipt,outcome:result.outcome,provider:result.provider,text:result.text))
            guard ack.ok,ack.receipt==result.receipt else{throw WorkspaceConnectionError.invalid}
            try await markDelivered(ack.receipt,device:device)
            try MacWorkspaceKeychain.remove(name)
        } catch let e as WorkspaceConnectionError {
            // Cancelled remote tasks are terminal; do not discard an uncertain outbox.
            if case .http(409,_) = e {
                let jobs:WorkspaceJobs=try await api.get("device/tasks")
                if jobs.tasks.contains(where:{$0.id==claim.id && $0.state=="cancelled"}) {try MacWorkspaceKeychain.remove(name);return}
            }
            throw e
        }
    }
}
// One local transport owner across the window and the independent launch agent.
// Never remove the lock file: the kernel releases an open flock on process exit.
private final class MacExecutionLock {
    private let fd: Int32
    private init(_ fd: Int32) { self.fd = fd }
    deinit { _ = flock(fd, LOCK_UN); _ = Darwin.close(fd) }
    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Kelvin/Engine/transport-review", isDirectory:true)
    }
    static func acquire() throws -> MacExecutionLock? {
        let root = directory
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var info = stat()
        guard Darwin.lstat(root.path, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(),
              (info.st_mode & 0o077) == 0 else { throw WorkspaceConnectionError.invalid }
        let path=root.appendingPathComponent("executor.lock").path
        let fd=Darwin.open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        guard fd >= 0 else { throw WorkspaceConnectionError.invalid }
        guard Darwin.fstat(fd,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(), (info.st_mode & 0o077) == 0 else {
            _ = Darwin.close(fd); throw WorkspaceConnectionError.invalid
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let code=errno; _ = Darwin.close(fd)
            if code == EWOULDBLOCK || code == EAGAIN { return nil }
            throw WorkspaceConnectionError.invalid
        }
        return MacExecutionLock(fd)
    }
    static var drainRequested: Bool {
        FileManager.default.fileExists(atPath:directory.appendingPathComponent("drain").path)
    }
}
@MainActor final class MacWorkspaceModel: ObservableObject {
    @Published private(set) var device: WorkspaceDevice?
    @Published private(set) var jobs: [WorkspaceJob] = []
    @Published private(set) var online = false
    @Published private(set) var running = false
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var pendingSubmission = false
    @Published private(set) var hasCredential = false
    @Published var text = ""
    @Published var priority = false
    @Published var mode = "held"
    @Published var tool = "system.health"
    @Published var routed = false
    @Published var agent = "kelvin"
    @Published var providerPreference = "auto"
    @Published var projectID = ""
    @Published var allowEngine = false
    @Published private(set) var engineReady = KelvinRustBridge.installed
    @Published private(set) var engineError: String?
    @Published private(set) var otherExecutorOwnsTransport = false
    private let backgroundReview: Bool
    private let standaloneWorker: Bool
    private var workerDrainRequested: Bool {MacExecutionLock.drainRequested || (standaloneWorker && !KelvinZeroRuntime.startRequested)}
    private var executionLock: MacExecutionLock?
    var backgroundCanContinue: Bool {
        backgroundReview && executionLock != nil && hasCredential &&
        ((!accessRejected && !workerDrainRequested) || busy || !engineSlots.isEmpty)
    }
    private var engineSlots = Set<Int>()
    private var lastScheduleTick=Date.distantPast
    private var credential: String?
    private var poll: Task<Void, Never>?
    private var currentClaim: WorkspaceClaim?
    private var pending: MacPending?
    private var keychainReady = true
    private var accessRejected = false
    var canPair: Bool { keychainReady && !accessRejected && device == nil && !busy }
    var status: String {
        if !online { return "Offline" }
        if KelvinZeroRuntime.isDesktop && !backgroundReview { return "Check Zero-Setup background service" }
        if otherExecutorOwnsTransport { return "Transport owned by another Kelvin process" }
        return running ? "Worker running" : "Worker paused"
    }
    init(backgroundReview:Bool = false, standaloneWorker:Bool = false) {
        self.backgroundReview=backgroundReview
        self.standaloneWorker=standaloneWorker
        do {
            if let data = try MacWorkspaceKeychain.read("credential") {
                guard let value = String(data: data, encoding: .utf8), value.utf8.count == 43 else { throw WorkspaceConnectionError.invalid }
                credential = value; hasCredential = true
                if let payload = try MacWorkspaceKeychain.read("pending") {
                    pending = try JSONDecoder().decode(MacPending.self, from: payload)
                    pendingSubmission = pending != nil
                }
            }
        } catch {
            keychainReady = false
            self.error = "Keychain unavailable"
        }
        if backgroundReview && keychainReady && hasCredential && KelvinRustBridge.installed && !workerDrainRequested {
            do {
                executionLock=try MacExecutionLock.acquire()
                running=executionLock != nil
                allowEngine=running
            } catch {
                self.error="Background transport lock unavailable"
            }
        }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
    }
    func finishBackgroundReview() async {
        guard backgroundReview, executionLock != nil, !busy, engineSlots.isEmpty else { return }
        running=false; allowEngine=false; poll?.cancel()
        if !accessRejected, let credential {
            // Final best-effort paused heartbeat; failure is not a successful drain receipt.
            do {
                let _:WorkspaceOK=try await WorkspaceAPI(token:credential).post("device/heartbeat", WorkspaceHeartbeat(running:false,protocolVersion:KelvinRustBridge.installed ? 2 : 1,operatorVersion:KelvinRustBridge.operatorInstalled ? 1 : 0))
            } catch { /* server may still show last heartbeat until it expires */ }
        }
    }
    private func releasePausedOwner() {
        if !backgroundReview && !running && !busy && engineSlots.isEmpty { executionLock=nil }
    }
    private func report(_ e: Error) {
        online = false
        error = (e as? WorkspaceConnectionError)?.display ?? "Connection unavailable"
        if (e as? WorkspaceConnectionError)?.disconnected == true {
            running = false; device = nil; jobs = []; currentClaim = nil; accessRejected = true
        }
    }
    private func refresh(_ api: WorkspaceAPI) async throws {
        let status: WorkspaceDeviceResult = try await api.get("device/status")
        let list: WorkspaceJobs = try await api.get("device/tasks")
        if let pending, pending.deviceId != status.device.id {
            // Never send an outbox entry to a different workstation/account.
            throw WorkspaceConnectionError.invalid
        }
        device = status.device; jobs = list.tasks; online = true; error = nil; accessRejected = false
    }
    private func tick() async {
        guard keychainReady, !accessRejected, let credential, !busy else { return }
        if backgroundReview {
            guard executionLock != nil else { return }
            if workerDrainRequested {
                running=false
                // No new claims during drain. Already-started slots finish/retain receipts.
                if engineSlots.isEmpty { return }
            }
        }
        busy = true
        defer { busy = false; releasePausedOwner() }
        let api = WorkspaceAPI(token: credential)
        do {
            // Heartbeat records contact separately from the worker's running state.
            try await refresh(api)
            engineReady = KelvinRustBridge.installed
            if KelvinZeroRuntime.isDesktop && !backgroundReview {return}
            // A paused window can read jobs but must not overwrite another worker's
            // heartbeat or claim cloud work. Hold the lock across the heartbeat.
            if executionLock == nil { executionLock=try MacExecutionLock.acquire() }
            otherExecutorOwnsTransport=executionLock == nil
            guard executionLock != nil else { return }
            if backgroundReview && workerDrainRequested { running=false }
            let _: WorkspaceOK = try await api.post("device/heartbeat", WorkspaceHeartbeat(running: running,protocolVersion:engineReady ? 2 : 1,operatorVersion:KelvinRustBridge.operatorInstalled ? 1 : 0))
            if backgroundReview && workerDrainRequested { running=false }
            if running, allowEngine, engineReady, let id=device?.id {
                if KelvinZeroRuntime.isDesktop && backgroundReview && !workerDrainRequested && Date().timeIntervalSince(lastScheduleTick)>=15 {
                    lastScheduleTick=Date()
                    do {_=try await KelvinZeroRuntime.call("schedule-tick",["device":id])}
                    catch {engineError="Local schedule tick unavailable"}
                }

                for slot in 0..<2 where !engineSlots.contains(slot) {
                    engineSlots.insert(slot)
                    Task { [weak self] in
                        defer {
                            self?.engineSlots.remove(slot)
                            self?.releasePausedOwner()
                        }
                        guard let self, self.running,
                              !self.backgroundReview || !self.workerDrainRequested else { return }
                        do { try await KelvinRustBridge.step(credential:credential,device:id,slot:slot); self.engineError=nil }
                        catch { self.engineError="Engine unavailable" }
                    }
                }
            }
            if backgroundReview && workerDrainRequested { running=false }
            if running {
                if currentClaim == nil {
                    let response: WorkspaceClaimResult = try await api.post("device/claim", WorkspaceEmpty())
                    currentClaim = response.claim
                }
                if running, let claim = currentClaim {
                    do {
                        // The only claimable operation is a server round-trip diagnostic.
                        let receipt: WorkspaceOK = try await api.post("device/complete", WorkspaceCompletion(id: claim.id, lease: claim.lease))
                        guard receipt.ok, receipt.result == "connectivity_verified" else { throw WorkspaceConnectionError.invalid }
                        currentClaim = nil
                    } catch let fault as WorkspaceConnectionError {
                        if case .http(409, _) = fault { currentClaim = nil } else { throw fault }
                    }
                    try await refresh(api)
                }
            }
        } catch { report(error) }
    }
    func toggleWorker() {
        if KelvinZeroRuntime.isDesktop {error="Manage background execution in Kelvin Zero-Setup";return}
        if running { running = false; releasePausedOwner(); return }
        guard online, device != nil else { return }
        do {
            if executionLock == nil { executionLock=try MacExecutionLock.acquire() }
            guard executionLock != nil else {
                otherExecutorOwnsTransport=true
                error="Pause the background review service before starting the window worker"
                return
            }
            otherExecutorOwnsTransport=false
        } catch { self.error="Transport lock unavailable"; return }
        running = true
        Task { await tick() }
    }
    func pair(_ raw: String) async {
        guard canPair else { return }
        do {
            if executionLock == nil { executionLock=try MacExecutionLock.acquire() }
            guard executionLock != nil else { error="Stop the background review service before pairing";return }
        } catch { self.error="Transport lock unavailable"; return }
        defer { releasePausedOwner() }
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.utf8.count == 43, code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            error = "Invalid pairing code"; return
        }
        busy = true
        defer { busy = false; releasePausedOwner() }
        do {
            // Save before activation; if the response is lost, restart can still authenticate.
            let secret: String
            if let credential { secret = credential }
            else {
                secret = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
                    .base64EncodedString().replacingOccurrences(of: "+", with: "-")
                    .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
                try MacWorkspaceKeychain.save(Data(secret.utf8), account: "credential")
                credential = secret; hasCredential = true
            }
            let _: WorkspaceActivation = try await WorkspaceAPI(token: code).post("device/activate", WorkspaceActivateRequest(credential: secret))
            try await refresh(WorkspaceAPI(token: secret))
        } catch { report(error) }
    }
    func submit(diagnostic: Bool = false) async {
        guard let device, online, !busy, pending == nil else { return }
        let useV2 = !diagnostic && mode != "held" && routed
        if useV2 && (!engineReady || device.engine_protocol != 2) {error="Update and connect the Mac worker for agent routing";return}
        if !diagnostic && mode=="tool" && !useV2 && !WorkspaceRoute.legacyTools.contains(tool){error="Choose a legacy tool or enable agent routing";return}
        let useOperator=useV2 && mode=="tool" && WorkspaceRoute.isOperator(tool)
        if useOperator && (!KelvinRustBridge.operatorInstalled || device.engine_operator != 1){error="Update the Mac operator extension";return}
        let toolContent=WorkspaceRoute.toolText(tool,project:projectID)
        if !diagnostic && mode=="tool" && toolContent==nil{error="Invalid project ID";return}
        let content = diagnostic ? "" : mode == "tool" ? (toolContent ?? "") : text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard diagnostic || (!content.isEmpty && content.utf16.count <= 8000 && content.utf8.count <= 12000) else {
            error = "Invalid task text"; return
        }
        let entry = MacPending(deviceId: device.id, intent: UUID().uuidString, kind: diagnostic ? "diagnostic" : "request",
                               text: content, priority: !diagnostic && priority, mode: diagnostic ? nil : mode,
                               engineProtocol:useV2 ? 2 : nil,agent:useV2 ? (mode=="tool" ? WorkspaceRoute.toolAgent(tool) : agent) : nil,
                               providerPreference:useV2 ? (mode=="tool" ? "auto" : providerPreference) : nil,operatorVersion:useOperator ? 1 : nil)
        do {
            try MacWorkspaceKeychain.save(JSONEncoder().encode(entry), account: "pending")
            pending = entry; pendingSubmission = true
            await retrySubmission()
        } catch { report(error) }
    }
    func retrySubmission() async {
        guard let pending, let device, pending.deviceId == device.id, let credential, online, !busy else { return }
        busy = true
        defer { busy = false; releasePausedOwner() }
        let api = WorkspaceAPI(token: credential)
        do {
            let response: WorkspaceTaskResult = try await api.post("device/submit", pending.submission)
            guard response.task.intent.lowercased() == pending.intent.lowercased() else { throw WorkspaceConnectionError.invalid }
            try MacWorkspaceKeychain.remove("pending")
            if pending.kind == "request", text.trimmingCharacters(in: .whitespacesAndNewlines) == pending.text { text = "" }
            self.pending = nil; pendingSubmission = false
            try await refresh(api)
        } catch { report(error) }
    }
    func cancel(_ id: String) async {
        guard let credential, online, !busy else { return }
        busy = true
        defer { busy = false; releasePausedOwner() }
        let api = WorkspaceAPI(token: credential)
        do {
            let _: WorkspaceOK = try await api.post("device/cancel", WorkspaceID(id: id))
            try await refresh(api)
        } catch { report(error) }
    }
    func disconnect(forgetLocally: Bool) async {
        guard let credential, !busy, engineSlots.isEmpty else { error="Wait until active tasks finish";return }
        do {
            if executionLock == nil { executionLock=try MacExecutionLock.acquire() }
            guard executionLock != nil else { error="Drain and stop the background review service before disconnecting";return }
        } catch { self.error="Transport lock unavailable";return }
        busy = true; running = false
        defer { busy = false; releasePausedOwner() }
        do {
            if !forgetLocally {
                do {
                    let _: WorkspaceOK = try await WorkspaceAPI(token: credential).post("device/disconnect", WorkspaceEmpty())
                } catch let fault as WorkspaceConnectionError {
                    guard fault.disconnected else { throw fault }
                }
            }
            try MacWorkspaceKeychain.remove("pending")
            try MacWorkspaceKeychain.remove("credential")
            self.credential = nil; hasCredential = false; pending = nil; pendingSubmission = false
            device = nil; jobs = []; text = ""; online = false; currentClaim = nil; accessRejected = false; error = nil
        } catch { report(error) }
    }
}

private enum MacSection: String, CaseIterable, Identifiable {
    case kelvin, activity, device
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self { case .kelvin: return "Kelvin"; case .activity: return "Activity"; case .device: return "Workstations" }
    }
    var icon: String {
        switch self { case .kelvin: return "sparkle"; case .activity: return "list.bullet.rectangle"; case .device: return "laptopcomputer" }
    }
}

@MainActor @main struct KelvinMacEntrypoint {
    static func main() async {
        let standalone=CommandLine.arguments.dropFirst().elementsEqual(["--kelvin-zero-worker"])
        if standalone {
            guard KelvinZeroRuntime.bundled, KelvinZeroRuntime.installedLocation, KelvinZeroRuntime.startRequested, !KelvinZeroRuntime.legacyPresent() else{return}
        }
        if standalone || CommandLine.arguments.dropFirst().elementsEqual(["--kelvin-background-review"]) || CommandLine.arguments.dropFirst().elementsEqual(["--kelvin-background-worker"]) {
            // An explicit local review invocation, never activated by pairing or a UI launch.
            // Same signed executable and Keychain identity as the Mac window.
            if KelvinZeroRuntime.isDesktop && !standalone && !KelvinZeroRuntime.allowedMigrationWorker{return}
            let model=standalone ? MacWorkspaceModel(backgroundReview:true,standaloneWorker:true) : MacWorkspaceModel(backgroundReview:true)
            while model.backgroundCanContinue {
                do { try await Task.sleep(for:.seconds(1)) } catch { break }
            }
            await model.finishBackgroundReview()
            return
        }
        KelvinMacApp.main()
    }
}

@MainActor struct KelvinMacApp: App {
    @StateObject private var model = MacWorkspaceModel()
    @AppStorage("kelvin.mac.accent") private var accent = "Amethyst"
    private var tint: Color {
        if accent == "Black" { return .primary }
        let hex = Self.palette.first(where: { $0.0 == accent })?.1 ?? 0x7948C5
        return Color(red: Double((hex >> 16) & 255)/255, green: Double((hex >> 8) & 255)/255, blue: Double(hex & 255)/255)
    }
    static let palette: [(String, UInt32)] = [
        ("Amethyst", 0x7948C5), ("Blue", 0x3067EF), ("Cyan", 0x00B2FD),
        ("Green", 0x03BB9D), ("Lime", 0xB8D811), ("Yellow", 0xFFCB3C),
        ("Orange", 0xFF7F67), ("Pink", 0xFF49AE), ("Magenta", 0xDE69DA),
        ("Purple", 0xA15DFF), ("Red", 0xD71920), ("Black", 0x0D0D0D)
    ]
    var body: some Scene {
        WindowGroup("Kelvin", id: "main") {
            MacWorkspaceView(model: model, accent: $accent).tint(tint).frame(minWidth: 720, minHeight: 480)
        }.defaultSize(width: 1000, height: 680)
        MenuBarExtra {
            MacMenu(model: model)
        } label: {
            Label("Kelvin", systemImage: model.online ? "bolt.circle.fill" : "bolt.slash.circle")
        }
    }
}
@MainActor private struct MacMenu: View {
    @ObservedObject var model: MacWorkspaceModel
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Text(LocalizedStringKey(model.status))
        Button("Open Kelvin") { openWindow(id: "main") }
        if !KelvinZeroRuntime.isDesktop {
            Button(LocalizedStringKey(model.running ? "Pause worker" : "Start worker")) { model.toggleWorker() }
                .disabled(!model.online && !model.running)
        }
        Divider()
        Button("Quit Kelvin") { NSApplication.shared.terminate(nil) }
    }
}

@MainActor private struct MacWorkspaceView: View {
    @ObservedObject var model: MacWorkspaceModel
    @Binding var accent: String
    @State private var section: MacSection? = .kelvin
    @State private var showZeroSetup=false
    @AppStorage("kelvin.zero.setup.presented") private var zeroSetupPresented=false
    @State private var jobID: String?
    @State private var code = ""
    @State private var send = false
    @State private var disconnect = false
    @State private var forget = false
    @State private var cancelID: String?
    private var selected: WorkspaceJob? { model.jobs.first { $0.id == jobID } }
    var body: some View {
        NavigationSplitView {
            List(selection: $section) {
                Section("Workspace") {
                    ForEach(MacSection.allCases) { item in Label(item.title, systemImage: item.icon).tag(item) }
                }
            }.listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: 8) {
                    Circle().fill(model.online ? Color.green : Color.secondary).frame(width: 8, height: 8)
                    Text(LocalizedStringKey(model.status)).font(.caption)
                    Spacer()
                }.padding(12)
            }.navigationSplitViewColumnWidth(min: 180, ideal: 220)
        } detail: {
            VStack(spacing: 0) {
                if let error = model.error {
                    Label(LocalizedStringKey(error), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    Divider()
                }
                switch section ?? .kelvin {
                case .kelvin: composer
                case .activity: activity
                case .device: devices
                }
            }
            .navigationTitle((section ?? .kelvin).title)
            .toolbar {
                ToolbarItem {
                    Button(LocalizedStringKey(model.running ? "Pause worker" : "Start worker"), systemImage: model.running ? "pause.circle" : "play.circle") {
                        if KelvinZeroRuntime.isDesktop {showZeroSetup=true}else{model.toggleWorker()}
                    }.disabled(!KelvinZeroRuntime.isDesktop && !model.online && !model.running)
                }
            }
        }
        .confirmationDialog("Send to workspace?", isPresented: $send) {
            Button("Send") { Task { await model.submit() } }
        } message: {
            Text(LocalizedStringKey(model.mode == "held" ? "The encrypted task will be stored on the server. Execution awaits the new engine. Do not include passwords or keys." : "Run selected mode on Mac. No passwords or keys."))
        }
        .confirmationDialog("Revoke workstation?", isPresented: $disconnect) {
            Button("Remove", role: .destructive) { Task { await model.disconnect(forgetLocally: false) } }
        }
        .confirmationDialog("Forget only on this Mac?", isPresented: $forget) {
            Button("Forget locally", role: .destructive) { Task { await model.disconnect(forgetLocally: true) } }
        } message: { Text("Revoke this workstation on your iPhone separately.") }
        .confirmationDialog("Cancel task?", isPresented: Binding(get: { cancelID != nil }, set: { if !$0 { cancelID = nil } }), presenting: cancelID) { id in
            Button("Cancel task", role: .destructive) { cancelID = nil; Task { await model.cancel(id) } }
        }
        .onChange(of: model.device?.id) { _, _ in jobID = nil }
        .sheet(isPresented:$showZeroSetup){KelvinZeroSetupView(model:model)}
        .task {if KelvinZeroRuntime.isDesktop && !zeroSetupPresented {zeroSetupPresented=true;showZeroSetup=true}}
    }
    private var composer: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Kelvin").font(.system(size: 38, weight: .semibold))
            if model.device == nil {
                Text("Connect Mac").font(.title2)
                Button("Workstations") { section = .device }.buttonStyle(.borderedProminent)
            } else {
                Text("New task").font(.title2.weight(.semibold))
                Picker("Execution",selection:$model.mode) {
                    Text("Draft").tag("held")
                    Text("AI answer").tag("answer")
                    Text("Local tool").tag("tool")
                }.pickerStyle(.segmented).disabled(model.pendingSubmission)
                if model.mode != "held" {
                    Toggle("Agent routing",isOn:$model.routed).disabled(model.pendingSubmission || !model.engineReady)
                        .onChange(of:model.routed){_,on in if !on && !WorkspaceRoute.legacyTools.contains(model.tool){model.tool="system.health"}}
                }
                if model.mode=="answer" && model.routed {
                    Picker("Agent",selection:$model.agent){ForEach(WorkspaceRoute.agents,id:\.self){Text(verbatim:$0).tag($0)}}
                    Picker("Provider",selection:$model.providerPreference){ForEach(WorkspaceRoute.providers,id:\.self){Text(verbatim:$0).tag($0)}}
                }
                if model.mode=="tool" {
                    Picker("Local tool",selection:$model.tool) {
                        ForEach(model.routed ? WorkspaceRoute.legacyTools+WorkspaceRoute.parityTools+(model.device?.engine_operator==1 ? WorkspaceRoute.operatorTools : []) : WorkspaceRoute.legacyTools,id:\.self){Text(verbatim:$0).tag($0)}
                    }
                    if model.routed && WorkspaceRoute.requiresOperatorInput(model.tool) {
                        TextField(model.tool=="operator.request" ? "Workflow JSON" : "Workflow ID",text:$model.projectID,axis:.vertical)
                        Text("Actions require local approval on Mac. Only workflow status returns to this app.").font(.caption)
                    } else if model.routed && WorkspaceRoute.requiresProject(model.tool) {
                        TextField("Enrolled project ID",text:$model.projectID)
                    }
                }
                TextEditor(text: $model.text).font(.body).padding(12).scrollContentBackground(.hidden)
                    .frame(minHeight: 150, maxHeight: 280)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.secondary.opacity(0.2)))
                    .accessibilityLabel("New task").disabled(model.pendingSubmission || model.mode=="tool")
                HStack {
                    Toggle("Priority", isOn: $model.priority).toggleStyle(.checkbox).disabled(model.pendingSubmission)
                    Spacer()
                    Button("Send", systemImage: "arrow.up.circle.fill") { send = true }
                        .buttonStyle(.borderedProminent).disabled(!model.online || model.busy || model.pendingSubmission || (model.mode != "tool" && model.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
                if model.pendingSubmission {
                    Button("Retry submission") { Task { await model.retrySubmission() } }.disabled(!model.online || model.busy)
                }
                Text(LocalizedStringKey(model.engineReady ? "Rust Engine" : "Engine not installed")).font(.callout).foregroundStyle(.secondary)
                Divider()
                Button("Check connection", systemImage: "network") { Task { await model.submit(diagnostic: true) } }
                    .disabled(!model.online || model.busy || model.pendingSubmission)
                Text("The Mac checks connectivity when its worker is running.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }.padding(32).frame(maxWidth: 680).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var activity: some View {
        HStack(spacing: 0) {
            List(selection: $jobID) {
                ForEach(model.jobs) { job in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(job.kind == "diagnostic" ? NSLocalizedString("Check connection", comment: "") : job.text).lineLimit(2)
                        Text(LocalizedStringKey(job.displayState)).font(.caption).foregroundStyle(.secondary)
                    }.tag(job.id)
                }
            }.frame(minWidth: 200, idealWidth: 280, maxWidth: 360)
            Divider()
            if let job = selected {
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        Text(job.kind == "diagnostic" ? NSLocalizedString("Check connection", comment: "") : job.text).font(.title2.weight(.semibold)).textSelection(.enabled)
                        Text(LocalizedStringKey(job.displayState)).foregroundStyle(.secondary)
                        Text(Date(timeIntervalSince1970: Double(job.updated)), style: .date)
                        Text(job.id).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        if job.verified { Label("Connectivity verified", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                        if let result=job.engineResult {
                            Divider(); Text(verbatim:result.provider).font(.caption).foregroundStyle(.secondary)
                            Text(verbatim:result.text).textSelection(.enabled)
                            if let receipt=job.engine_receipt { Text(verbatim:receipt).font(.caption.monospaced()).textSelection(.enabled) }
                        }
                        if job.cancellable { Button("Cancel task", role: .destructive) { cancelID = job.id }.disabled(!model.online || model.busy) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(28)
                }
            } else {
                ContentUnavailableView(model.jobs.isEmpty ? "No tasks" : "Choose", systemImage: "list.bullet.rectangle")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
    private var devices: some View {
        Form {
            Section("Kelvin Zero-Setup"){Button("Open setup"){showZeroSetup=true}}
            Section("Connect Mac") {
                if let device = model.device {
                    LabeledContent("Device name", value: device.name)
                    LabeledContent("Status") { Text(LocalizedStringKey(model.status)) }
                    LabeledContent("Rust Engine") { Text(LocalizedStringKey(model.engineReady ? "Ready" : "Engine not installed")) }
                    if let error=model.engineError { Text(LocalizedStringKey(error)).foregroundStyle(.orange) }
                    Toggle("Allow Rust execution",isOn:$model.allowEngine).disabled(!model.engineReady || KelvinZeroRuntime.isDesktop)
                    Text("Answers and read-only tools only.").font(.caption).foregroundStyle(.secondary)
                    LabeledContent("Expires") { Text(Date(timeIntervalSince1970: Double(device.expires)), style: .date) }
                    Button("Remove", role: .destructive) { disconnect = true }.disabled(model.busy)
                } else {
                    SecureField("Pairing code", text: $code)
                    Button("Connect Mac") {
                        let input = code; code = ""; Task { await model.pair(input) }
                    }.disabled(code.isEmpty || !model.canPair)
                    Text("Pairing gives access to the workspace queue only.").font(.caption).foregroundStyle(.secondary)
                }
                if model.hasCredential {
                    Button("Forget locally", role: .destructive) { forget = true }.disabled(model.busy)
                }
            }
            if let device=model.device, KelvinRustBridge.operatorInstalled {
                Section("Operator review") {
                    KelvinOperatorReview(deviceID:device.id).id(device.id)
                }
            }
            Section("Appearance") {
                Picker("Accent color", selection: $accent) {
                    ForEach(KelvinMacApp.palette.map { $0.0 }, id: \.self) { name in
                        Text(LocalizedStringKey(name)).tag(name)
                    }
                }
            }
        }.formStyle(.grouped).padding(16)
    }
}


// Local review only. Remote callers cannot reach the approve/execute commands.
private struct KelvinOperatorReview: View {
    let deviceID:String
    @State private var workflowID=""
    @State private var review:Review?
    @State private var busy=false
    @State private var confirm=false
    @State private var message=""
    private struct Review:Sendable {
        let id:String;let state:String;let agent:String;let digest:String;let configDigest:String;let plan:String
        init(_ data:Data)throws{
            guard let obj=try JSONSerialization.jsonObject(with:data) as? [String:Any],
                  let id=obj["id"] as? String,let state=obj["state"] as? String,let agent=obj["agent"] as? String,
                  let digest=obj["digest"] as? String,let config=obj["current_config_digest"] as? String,
                  let plan=obj["plan"],JSONSerialization.isValidJSONObject(plan) else{throw WorkspaceConnectionError.invalid}
            self.id=id;self.state=state;self.agent=agent;self.digest=digest;self.configDigest=config
            self.plan=String(decoding:try JSONSerialization.data(withJSONObject:plan,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self)
        }
    }
    private static func command(deviceID:String,args:[String]) async throws -> Data{
        try await Task.detached(priority:.utility){
            guard UUID(uuidString:deviceID) != nil,KelvinRustBridge.operatorInstalled else{throw WorkspaceConnectionError.invalid}
            let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Kelvin/Engine/0.3.0/state/").appendingPathComponent(deviceID).appendingPathComponent("operator")
            let script=KelvinRustBridge.binary.deletingLastPathComponent().appendingPathComponent("operator/kelvin_operator.py")
            let p=Process()
            if KelvinZeroRuntime.isDesktop {
                p.executableURL=KelvinZeroRuntime.python
                p.arguments=["-B","-E","-s",script.path,"--root",root.path]+args
            } else {
                p.executableURL=URL(fileURLWithPath:"/usr/bin/env")
                p.arguments=["python3",script.path,"--root",root.path]+args
            }
            p.environment=["HOME":FileManager.default.homeDirectoryForCurrentUser.path,"PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin","LANG":"en_US.UTF-8"]
            let pipe=Pipe();p.standardOutput=pipe;p.standardError=FileHandle.nullDevice;p.standardInput=FileHandle.nullDevice
            try p.run()
            var bytes=Data()
            while let b=try pipe.fileHandleForReading.read(upToCount:8192),!b.isEmpty{
                guard bytes.count+b.count<=131072 else{p.terminate();throw WorkspaceConnectionError.invalid}
                bytes.append(b)
            }
            p.waitUntilExit()
            guard p.terminationStatus==0 else{throw WorkspaceConnectionError.invalid}
            return bytes
        }.value
    }
    var body:some View{
        VStack(alignment:.leading,spacing:9){
            TextField("Workflow ID",text:$workflowID).disabled(busy)
                .onChange(of:workflowID){_,_ in review=nil;message=""}
            Button("Review workflow"){
                guard let id=UUID(uuidString:workflowID)?.uuidString.lowercased() else{return}
                busy=true;review=nil;message=""
                Task{
                    defer{busy=false}
                    do{review=try Review(await Self.command(deviceID:deviceID,args:["review",id]))}
                    catch{message="Could not read local workflow."}
                }
            }.disabled(busy || UUID(uuidString:workflowID)==nil)
            if let r=review {
                LabeledContent("Agent",value:r.agent)
                LabeledContent("Workflow state",value:r.state)
                ScrollView{Text(verbatim:r.plan).font(.system(.caption,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}.frame(maxHeight:220)
                Text("Approval applies to these exact steps and the reviewed local configuration. External actions may be irreversible.").font(.caption).foregroundStyle(.secondary)
                Text(verbatim:r.configDigest).font(.system(.caption2,design:.monospaced)).textSelection(.enabled)
                if r.state=="pending"{
                    Button("Approve and run"){confirm=true}.buttonStyle(.borderedProminent).disabled(busy)
                    Button("Deny",role:.destructive){
                        busy=true;Task{defer{busy=false};do{_=try await Self.command(deviceID:deviceID,args:["deny",r.id]);review=try Review(await Self.command(deviceID:deviceID,args:["review",r.id]))}catch{message="Denial unavailable."}}
                    }.disabled(busy)
                }
            }
            if busy{ProgressView()}
            if !message.isEmpty{Text(verbatim:message).font(.caption).foregroundStyle(.secondary)}
        }
        .confirmationDialog("Approve these exact actions on this Mac?",isPresented:$confirm){
            if let r=review {
                Button("Approve and execute",role:.destructive){
                    busy=true;message=""
                    Task{
                        defer{busy=false}
                        do{_=try await Self.command(deviceID:deviceID,args:["approve",r.id,r.digest,r.configDigest])
                            _=try await Self.command(deviceID:deviceID,args:["execute",r.id])
                            message="Review local workflow result."
                        }catch{message="Execution denied, failed, or uncertain. Inspect before retrying."}
                        review=try? Review(await Self.command(deviceID:deviceID,args:["review",r.id]))
                    }
                }
            }
        }
    }
}
