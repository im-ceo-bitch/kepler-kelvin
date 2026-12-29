import SwiftUI

@MainActor struct KelvinWorkspaceMobile: View {
    @ObservedObject var state: AppState
    let drafts: [KelvinTaskDraft]
    let scope: UUID
    let epoch: UUID
    var devicesOnly = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var devices: [WorkspaceDevice] = []
    @State private var jobs: [WorkspaceJob] = []
    @State private var serverTime: Int = 0
    @State private var deviceID: String?
    @State private var draftID: UUID?
    @State private var mode = "held"
    @State private var selectedTool = "system.health"
    @State private var routed = false
    @State private var agent = "kelvin"
    @State private var providerPreference = "auto"
    @State private var projectID = ""
    private var operatorDevice:Bool {activeDevices.first(where:{$0.id==deviceID})?.engine_operator==1}
    private var routedDevice:Bool {activeDevices.first(where:{$0.id==deviceID})?.engine_protocol==2}
    @State private var toolIntent = UUID()
    @State private var pair: WorkspacePair?
    @State private var pairName = "MacBook"
    @State private var failure: String?
    @State private var working = false
    @State private var pending: WorkspaceSubmission?
    @State private var diagnosticIntent = UUID()
    @State private var mounted = false
    @State private var refreshing = false
    @State private var operationTask: Task<Void, Never>?
    @State private var revision = UUID()
    @State private var revoke: WorkspaceDevice?
    @State private var cancel: WorkspaceJob?
    @State private var loaded = false
    private var valid: Bool {
        mounted && !state.session.isLocal && !state.retired && !state.sessionExpired && state.vaultAuthorized &&
        state.workspace == scope && state.vaultAuthorizationEpoch == epoch && phase == .active
    }
    private var activeDevices: [WorkspaceDevice] { devices.filter { $0.active && $0.expires > serverTime } }
    private var draft: KelvinTaskDraft? { drafts.first { $0.id == draftID } }
    private var api: WorkspaceAPI { WorkspaceAPI(token: state.session.token) }
    var body: some View {
        NavigationStack {
            Group {
                if state.session.isLocal {
                    ContentUnavailableView("Sign in to connect Mac", systemImage: "person.crop.circle")
                } else if valid {
                    list
                } else {
                    Color.clear
                }
            }
            .navigationTitle("Workstations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .privacySensitive()
        .task {
            mounted = true
            while !Task.isCancelled, valid {
                if !working { await refresh() }
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
            }
        }
        .onChange(of: phase) { _, next in if next != .active { reset(); dismiss() } }
        .onChange(of: state.vaultAuthorizationEpoch) { _, _ in reset(); dismiss() }
        .onChange(of: state.workspace) { _, _ in reset(); dismiss() }
        .onChange(of: state.sessionExpired) { _, expired in if expired { reset(); dismiss() } }
        .onDisappear { mounted = false; reset() }
        .confirmationDialog("Send to workspace?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), titleVisibility: .visible, presenting: pending) { submission in
            Button("Send") { pending = nil; perform { try await submit(submission) } }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { submission in
            Text(LocalizedStringKey(submission.kind == "diagnostic" ? "The Mac checks connectivity when its worker is running." : (submission.mode ?? "held") == "held" ? "The encrypted task will be stored on the server. Execution awaits the new engine. Do not include passwords or keys." : "Run selected mode on Mac. No passwords or keys."))
        }
        .confirmationDialog("Revoke workstation?", isPresented: Binding(get: { revoke != nil }, set: { if !$0 { revoke = nil } }), presenting: revoke) { d in
            Button("Remove", role: .destructive) { revoke = nil; perform { let _: WorkspaceOK = try await api.post("revoke", WorkspaceID(id: d.id)) } }
        }
        .confirmationDialog("Cancel task?", isPresented: Binding(get: { cancel != nil }, set: { if !$0 { cancel = nil } }), presenting: cancel) { job in
            Button("Cancel task", role: .destructive) { cancel = nil; perform { let _: WorkspaceOK = try await api.post("cancel", WorkspaceID(id: job.id)) } }
        }
        .sheet(item: $pair, onDismiss: { pair = nil }) { value in
            NavigationStack {
                Form {
                    Section("Pairing code") {
                        Text(verbatim: value.code).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        Text("Enter this code in Kelvin on your Mac within ten minutes. It grants task access only.").foregroundStyle(.secondary)
                    }
                }
                .privacySensitive()
                .navigationTitle("Connect Mac")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { pair = nil } } }
            }
        }
    }
    private var list: some View {
        List {
            if let failure { Section { Label(LocalizedStringKey(failure), systemImage: "exclamationmark.triangle").foregroundStyle(.orange) } }
            Section("Connect Mac") {
                TextField("Device name", text: $pairName)
                Button("Create pairing code") { perform { let value: WorkspacePair = try await api.post("pair", WorkspacePairRequest(name: pairName)); if valid && !Task.isCancelled { pair = value } } }.disabled(working || !loaded || pairName.trimmingCharacters(in: .whitespaces).isEmpty || pairName.count > 60)
                Text("Pairing gives access to the workspace queue only.").font(.footnote).foregroundStyle(.secondary)
            }
            Section("Devices") {
                ForEach(devices) { d in
                    HStack {
                        Image(systemName: "laptopcomputer").foregroundStyle(.secondary)
                        VStack(alignment: .leading) {
                            Text(d.name)
                            if d.expires <= serverTime {
                                Text("Expired").font(.caption).foregroundStyle(.secondary)
                            } else if let seen = d.last_seen {
                                Text(LocalizedStringKey(serverTime - seen > 35 ? "Offline" : d.worker_running == 1 ? "Worker running" : "Worker paused"))
                                    .font(.caption).foregroundStyle(.secondary)
                                Text(Date(timeIntervalSince1970: Double(seen)), style: .relative).font(.caption2).foregroundStyle(.secondary)
                            } else { Text("Awaiting pairing").font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if d.expires <= serverTime {
                            Button("Renew pairing") {
                                perform {
                                    let value: WorkspacePair = try await api.post("pair", WorkspacePairRequest(name: d.name, deviceId: d.id))
                                    if valid && !Task.isCancelled { pair = value }
                                }
                            }.buttonStyle(.borderless).disabled(working)
                        }
                        Button("Remove", role: .destructive) { revoke = d }.buttonStyle(.borderless).disabled(working)
                    }
                }
                if loaded && devices.isEmpty { Text("No connected workstations").foregroundStyle(.secondary) }
            }
            if !devicesOnly { taskSections }
        }
        .onChange(of:deviceID){_,_ in routed=false;selectedTool="system.health";toolIntent=UUID()}
        .refreshable { await refresh() }
        .disabled(working || refreshing)
        .overlay { if working || (!loaded && refreshing) { ProgressView() } }
    }
    @ViewBuilder private var taskSections: some View {
        Section("New task") {
            Picker("Device", selection: $deviceID) {
                Text("Choose").tag(String?.none)
                ForEach(activeDevices) { d in Text(d.name).tag(Optional(d.id)) }
            }
            Picker("Execution",selection:$mode) {
                Text("Draft").tag("held")
                Text("AI answer").tag("answer")
                Text("Local tool").tag("tool")
            }
            if mode != "held" {
                Toggle("Agent routing",isOn:$routed).disabled(!routedDevice)
                    .onChange(of:routed){_,on in
                        toolIntent=UUID()
                        if !on && !WorkspaceRoute.legacyTools.contains(selectedTool){selectedTool="system.health"}
                    }
            }
            if mode=="answer" && routed {
                Picker("Agent",selection:$agent){ForEach(WorkspaceRoute.agents,id:\.self){Text(verbatim:$0).tag($0)}}
                Picker("Provider",selection:$providerPreference){ForEach(WorkspaceRoute.providers,id:\.self){Text(verbatim:$0).tag($0)}}
            }
            if mode == "tool" {
                Picker("Local tool", selection:$selectedTool) {
                    ForEach(routed ? WorkspaceRoute.legacyTools+WorkspaceRoute.parityTools+(operatorDevice ? WorkspaceRoute.operatorTools : []) : WorkspaceRoute.legacyTools,id:\.self){Text(verbatim:$0).tag($0)}
                }.onChange(of:selectedTool){_,_ in toolIntent=UUID()}
                if routed && WorkspaceRoute.requiresOperatorInput(selectedTool){
                    TextField(selectedTool=="operator.request" ? "Workflow JSON" : "Workflow ID",text:$projectID,axis:.vertical).onChange(of:projectID){_,_ in toolIntent=UUID()}
                    Text("Actions require local approval on Mac. Only workflow status returns to this app.").font(.caption)
                } else if routed && WorkspaceRoute.requiresProject(selectedTool){
                    TextField("Enrolled project ID",text:$projectID).onChange(of:projectID){_,_ in toolIntent=UUID()}
                }
                Button("Send") {
                    guard let deviceID,(!routed || routedDevice),(!WorkspaceRoute.isOperator(selectedTool) || operatorDevice),let content=WorkspaceRoute.toolText(selectedTool,project:projectID) else{return}
                    pending=WorkspaceSubmission(deviceId:deviceID,intent:toolIntent.uuidString,kind:"request",text:content,priority:false,mode:"tool",
                        engineProtocol:routed ? 2 : nil,agent:routed ? WorkspaceRoute.toolAgent(selectedTool) : nil,providerPreference:routed ? "auto" : nil,operatorVersion:WorkspaceRoute.isOperator(selectedTool) ? 1 : nil)
                }.disabled(working || !loaded || deviceID==nil || (routed && !routedDevice) || (WorkspaceRoute.isOperator(selectedTool) && !operatorDevice) || WorkspaceRoute.toolText(selectedTool,project:projectID)==nil)
            } else {
            Picker("Draft", selection: $draftID) {
                Text("Choose").tag(UUID?.none)
                ForEach(drafts) { item in Text(String(item.text.prefix(64))).tag(Optional(item.id)) }
            }
            Button("Submit draft") {
                guard let deviceID, let draft else { return }
                let v2=mode=="answer" && routed
                guard !v2 || routedDevice else{return}
                let intent=v2 ? WorkspaceRoute.routedIntent(revision:draft.revision,device:deviceID,agent:agent,provider:providerPreference) : draft.revision.uuidString
                pending = WorkspaceSubmission(deviceId: deviceID, intent: intent, kind: "request", text: draft.text, priority: draft.isPriority, mode: mode,
                    engineProtocol:v2 ? 2 : nil,agent:v2 ? agent : nil,providerPreference:v2 ? providerPreference : nil)
            }.disabled(working || !loaded || deviceID == nil || draft == nil || (mode=="answer" && routed && !routedDevice))
            }
            Button("Check connection") {
                guard let deviceID else { return }
                pending = WorkspaceSubmission(deviceId: deviceID, intent: diagnosticIntent.uuidString, kind: "diagnostic", text: "", priority: false)
            }.disabled(working || !loaded || deviceID == nil)
        }
        Section("Tasks") {
            ForEach(jobs) { job in
                NavigationLink {
                    detail(job.id)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(job.text).lineLimit(2)
                        Text(LocalizedStringKey(job.displayState)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if loaded && jobs.isEmpty { Text("No tasks").foregroundStyle(.secondary) }
        }
    }
    @ViewBuilder private func detail(_ id: String) -> some View {
        if let job = jobs.first(where: { $0.id == id }) {
            Form {
                Section("Task") { Text(job.text); Text(LocalizedStringKey(job.displayState)); if job.engine_protocol==2,let agent=job.engine_agent {Text(verbatim:agent).font(.caption)}; Text(job.id).font(.caption).textSelection(.enabled) }
                if job.verified { Label("Connectivity verified", systemImage: "checkmark.circle").foregroundStyle(.green) }
                if let result=job.engineResult {
                    Section {
                        Text(verbatim:result.provider).foregroundStyle(.secondary)
                        Text(verbatim:result.text).textSelection(.enabled)
                        if let receipt=job.engine_receipt { Text(verbatim:receipt).font(.caption.monospaced()).textSelection(.enabled) }
                    }
                }
                if job.cancellable { Button("Cancel task", role: .destructive) { cancel = job }.disabled(working) }
            }.navigationTitle("Task")
        } else { ContentUnavailableView("Task or device unavailable", systemImage: "clock") }
    }
    private func reset() {
        operationTask?.cancel(); operationTask = nil; revision = UUID(); devices = []; jobs = []; pair = nil; pending = nil; revoke = nil; cancel = nil; loaded = false
    }
    private func refresh() async {
        guard valid, !refreshing else { return }
        refreshing = true
        let generation = revision
        defer { refreshing = false }
        do {
            let ds: WorkspaceDevices = try await api.get("devices")
            guard valid, generation == revision, !Task.isCancelled else { return }
            if devicesOnly {
                // Opening Devices never requests the user's queue or local drafts.
                devices = ds.devices; serverTime = ds.serverTime
            } else {
                let ts: WorkspaceJobs = try await api.get("tasks")
                guard valid, generation == revision, !Task.isCancelled else { return }
                devices = ds.devices; jobs = ts.tasks; serverTime = ts.serverTime
            }
            loaded = true; failure = nil
            if !activeDevices.contains(where: { $0.id == deviceID }) { deviceID = activeDevices.first?.id }
        } catch {
            guard valid, generation == revision, !Task.isCancelled else { return }
            failure = (error as? WorkspaceConnectionError)?.display ?? "Connection unavailable"
            loaded = false
        }
    }
    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard valid, !working, !refreshing else { return }
        working = true
        operationTask = Task {
            defer { working = false; operationTask = nil }
            do { try await operation(); guard valid else { reset(); return }; await refresh() }
            catch { if valid { failure = (error as? WorkspaceConnectionError)?.display ?? "Connection unavailable" } }
        }
    }
    private func submit(_ input: WorkspaceSubmission) async throws {
        guard !devicesOnly else { throw WorkspaceConnectionError.invalid }
        let _: WorkspaceTaskResult = try await api.post("submit", input)
        if input.kind == "diagnostic", valid, !Task.isCancelled { diagnosticIntent = UUID() }
        if input.mode == "tool", valid, !Task.isCancelled { toolIntent = UUID() }
    }
}
