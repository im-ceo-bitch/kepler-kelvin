import SwiftUI
import AppKit
import UniformTypeIdentifiers
import ServiceManagement

@MainActor struct KelvinZeroSetupView: View {
    @ObservedObject var model: MacWorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var busy = false
    @State private var message = ""
    @State private var pairedCode = ""
    @State private var health: [String:Any] = [:]
    @State private var legacyDetected = true
    @State private var service = "Not checked"
    @State private var migration: [String:Any] = [:]
    @State private var inventory: [String:Any] = [:]
    @State private var dispositions: [String:String] = [:]
    @State private var primaryConfig = ""
    @State private var secondaryConfig = ""
    @State private var primaryPublisher = "kelvin-connect"
    @State private var firstToken = ""
    @State private var secondToken = ""
    @State private var firstOwner = ""
    @State private var secondOwner = ""
    @State private var firstAgent = "kelvin"
    @State private var secondAgent = "kelvin-engineer"
    @State private var selectedConfig = ""
    @State private var extraRoots: [String] = []
    @State private var password = ""
    @State private var command = ""
    @State private var confirm = false
    @State private var evidenceStage = "pre"
    @State private var evidenceKey = ""
    @State private var evidencePath = ""
    @State private var evidenceNote = ""
    @State private var importPath = ""
    @State private var importDigest = ""
    @State private var importSummary = ""
    @State private var importConfirm = false
    @State private var configConfirm = false
    @State private var scheduleRows:[[String:Any]] = []
    @State private var scheduleID=""
    @State private var scheduleDigest=""
    @State private var scheduleReview=""
    @State private var scheduleConfirm=false

    private let agents = ["kelvin","kelvin-engineer","sales-agency","sales-freelance","sales-linkedin"]
    private var phase:String {migration["phase"] as? String ?? "not_started"}
    private var digest:String {migration["plan_digest"] as? String ?? ""}
    private var engineOK:Bool {health["signature_verified"] as? Bool == true && (health["engine"] as? [String:Any])?["engine"] as? String == "1.0.0"}
    private var permissions:[String:Any] {health["permissions"] as? [String:Any] ?? [:]}
    private var access:Bool {permissions["accessibility"] as? Bool == true}
    private var screen:Bool {permissions["screenRecording"] as? Bool == true}
    private var providers:[[String:Any]] {health["providers"] as? [[String:Any]] ?? []}
    private var checks:[String] {
        migration["required_"+evidenceStage] as? [String] ?? inventory["required_"+evidenceStage] as? [String] ?? []
    }
    private var completed:[String] { (migration["evidence"] as? [String:[String]])?[evidenceStage] ?? [] }
    private var preReady:Bool {
        engineOK && access && screen && model.hasCredential && model.online && KelvinZeroRuntime.installedLocation
    }
    private var canPrepare:Bool {
        preReady && !primaryConfig.isEmpty && !secondaryConfig.isEmpty && !firstToken.isEmpty && !secondToken.isEmpty
            && !firstOwner.isEmpty && !secondOwner.isEmpty && inventory["services"] != nil
            && (phase=="not_started" || phase=="rolled_back")
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Image(systemName:"sparkles").font(.system(size:29,weight:.semibold)).foregroundStyle(Color(red:0.475,green:0.282,blue:0.773))
                VStack(alignment:.leading,spacing:2) {
                    Text("Kelvin Zero-Setup").font(.title2.bold())
                    Text("Local runtime and Mac permissions").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if busy {ProgressView().controlSize(.small)}
                Button("Done"){dismiss()}.disabled(busy)
            }
            Text("Changes stay on this Mac. External accounts and system permissions require your approval. OpenClaw is not removed automatically.")
                .font(.caption).foregroundStyle(.secondary)
            if !message.isEmpty {
                Text(verbatim:message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .padding(9).background(.quaternary,in:RoundedRectangle(cornerRadius:10))
            }
            TabView(selection:$tab) {
                onboarding.tabItem {Label("Setup",systemImage:"checkmark.circle")}.tag(0)
                migrationView.tabItem {Label("Migration",systemImage:"arrow.triangle.2.circlepath")}.tag(1)
                integrations.tabItem {Label("Integrations",systemImage:"puzzlepiece.extension")}.tag(2)
            }
            .disabled(busy)
        }
        .padding(18).frame(minWidth:760,idealWidth:820,minHeight:580,idealHeight:690)
        .task { if KelvinZeroRuntime.isDesktop {perform {try await refresh()} } }
        .confirmationDialog("Confirm the selected migration operation?",isPresented:$confirm,titleVisibility:.visible) {
            Button(commandTitle(command),role:command=="retire" || command=="rollback" ? .destructive : nil) {executeCommand()}
            Button("Cancel",role:.cancel){}
        } message: {Text("Only the recorded plan may be changed. Unresolved jobs, permissions, backup failures or conflicting files block progress.")}
        .confirmationDialog("Import the reviewed memory and schedules?",isPresented:$importConfirm) {
            Button("Import") {perform {
                guard let d=model.device?.id else {throw KelvinZeroRuntime.SetupError.denied}
                let result=try await KelvinZeroRuntime.call("import-apply",["device":d,"manifest":importPath,"digest":importDigest])
                message="Imported \(result["imported_memory"] ?? 0) memory entries and \(result["reviewed_schedules"] ?? 0) schedules. New schedules remain disabled."
                importDigest=""
            }}
            Button("Cancel",role:.cancel){}
        }
        .confirmationDialog("Enable this exact reviewed schedule?",isPresented:$scheduleConfirm) {
            Button("Enable schedule"){perform{
                guard let d=model.device?.id else{throw KelvinZeroRuntime.SetupError.denied}
                _=try await KelvinZeroRuntime.call("schedule-enable",["device":d,"id":scheduleID,"digest":scheduleDigest])
                scheduleDigest="";scheduleReview="";try await refreshSchedules()
                message="Schedule enabled. Generated actions remain pending local approval."
            }}
            Button("Cancel",role:.cancel){}
        }
        .confirmationDialog("Use this reviewed operator configuration?",isPresented:$configConfirm) {
            Button("Import configuration") {perform{
                guard let d=model.device?.id else{throw KelvinZeroRuntime.SetupError.denied}
                _=try await KelvinZeroRuntime.call("operator-config",["device":d,"config":selectedConfig])
                message="Local configuration enrolled. External operations still require exact approval."
            }}
            Button("Cancel",role:.cancel){}
        }
    }
    private var onboarding:some View {
        Form {
            Section("Application") {
                row("Desktop bundle",KelvinZeroRuntime.bundled)
                row("Installed in Applications",KelvinZeroRuntime.installedLocation)
                row("Embedded Rust and Python checked",engineOK)
                if !KelvinZeroRuntime.isDesktop {
                    Text("This is a TestFlight or development client. Install the signed Desktop DMG for local execution.").foregroundStyle(.orange)
                } else if !KelvinZeroRuntime.installedLocation {
                    Text("Move KelvinMac.app from the disk image into Applications, then reopen it.").foregroundStyle(.orange)
                }
                Button("Check local runtime") {perform{try await refresh()}}.disabled(!KelvinZeroRuntime.bundled || !KelvinZeroRuntime.installedLocation)
            }
            Section("System permissions") {
                HStack{row("Accessibility",access);Button("Request"){request("accessibility")}}
                HStack{row("Screen recording",screen);Button("Request"){request("screenRecording")}}
                Text("If macOS opens System Settings, enable access yourself and return here. No protection is bypassed.").font(.caption).foregroundStyle(.secondary)
                Button("Open file access settings (only if a required folder is denied)") {KelvinZeroRuntime.openPrivacy("Privacy_AllFiles")}
            }
            Section("Connect to Kelvin") {
                row("Paired device and server reachable",model.hasCredential && model.online)
                if !model.hasCredential {
                    HStack {SecureField("Pairing code from iPhone",text:$pairedCode)
                        Button("Connect"){let code=pairedCode;pairedCode="";perform{await model.pair(code);if !model.hasCredential {throw KelvinZeroRuntime.SetupError.message("Pairing incomplete. Check code or account.")}}}.disabled(pairedCode.isEmpty || !model.canPair)
                    }
                }
                if let error=model.error {Text(verbatim:error).foregroundStyle(.orange)}
            }
            Section("Background service") {
                LabeledContent("Login service",value:service)
                row("No legacy transport found",!legacyDetected)
                if legacyDetected {
                    Text("An existing OpenClaw or Kelvin transport was detected. Use Migration to stop and verify it before starting the replacement.")
                        .foregroundStyle(.orange)
                    Button("Open migration"){tab=1}
                } else {
                    Button("Enable background operation"){
                        perform {
                            guard preReady else{throw KelvinZeroRuntime.SetupError.message("Complete the checks and pairing before starting.")}
                            try KelvinZeroRuntime.enableStandalone()
                            service=KelvinZeroRuntime.serviceStatus()
                            message="Background registration requested. Confirm login items if prompted, then check server heartbeat."
                        }
                    }.buttonStyle(.borderedProminent).disabled(!preReady)
                    Button("Open Login Items settings"){SMAppService.openSystemSettingsLoginItems()}
                }
                if KelvinZeroRuntime.startRequested {
                    Button("Pause and drain standalone worker",role:.destructive){perform{try KelvinZeroRuntime.requestStop();message="Drain requested. Wait for active jobs before turning off the login item."}}
                }
                if service != "Not registered" && !KelvinZeroRuntime.startRequested {
                    Button("Turn off standalone login item when idle"){perform{try KelvinZeroRuntime.unregisterWhenIdle();service=KelvinZeroRuntime.serviceStatus()}}
                }
            }
        }.formStyle(.grouped)
    }
    private var migrationView:some View {
        Form {
            Section("Migration status") {
                LabeledContent("Phase",value:phase)
                if !digest.isEmpty {LabeledContent("Recorded plan"){Text(String(digest.prefix(16))+"…").font(.system(.caption,design:.monospaced))}}
                row("Encrypted backup read back",migration["backup_verified"] as? Bool == true)
                Button("Refresh status"){perform{try await refreshMigration()}}
                if phase=="not_started" || phase=="rolled_back" {
                    Button("Inspect existing services"){
                        perform {
                            inventory=try await KelvinZeroRuntime.call("inventory")
                            if let candidates=inventory["publisher_candidates"] as? [String:String] {
                                if primaryConfig.isEmpty{primaryConfig=candidates["primary"] ?? ""}
                                if secondaryConfig.isEmpty{secondaryConfig=candidates["secondary"] ?? ""}
                            }
                            dispositions=[:]
                            for i in inventory["services"] as? [[String:Any]] ?? [] {
                                if let l=i["label"] as? String{dispositions[l]=i["proposed"] as? String ?? "retire"}
                            }
                            message="Inventory only; no services changed."
                        }
                    }
                }
            }
            if phase=="not_started" || phase=="rolled_back" {
                Section("Local credentials and discovered services") {
                    file("Primary device.json",value:primaryConfig){primaryConfig=$0}
                    Picker("Primary publisher",selection:$primaryPublisher){Text("kelvin-connect").tag("kelvin-connect");Text("kelvin-connect-primary").tag("kelvin-connect-primary")}
                    file("Secondary device.json",value:secondaryConfig){secondaryConfig=$0}
                    SecureField("Primary bot token",text:$firstToken)
                    TextField("Primary owner chat ID",text:$firstOwner)
                    Picker("Primary bot agent",selection:$firstAgent){ForEach(agents,id:\.self){Text($0).tag($0)}}
                    SecureField("Secondary bot token",text:$secondToken)
                    TextField("Secondary owner chat ID",text:$secondOwner)
                    Picker("Secondary bot agent",selection:$secondAgent){ForEach(agents,id:\.self){Text($0).tag($0)}}
                    file("Reviewed operator configuration (optional)",value:selectedConfig){selectedConfig=$0}
                    Text("Tokens are entered locally and stored in private files outside legacy storage. No credentials appear in task results.").font(.caption).foregroundStyle(.secondary)
                    ForEach(dispositions.keys.sorted(),id:\.self){label in
                        Picker(label,selection:Binding(get:{dispositions[label] ?? "retire"},set:{dispositions[label]=$0})){
                            Text("Stop and preserve").tag("retire")
                            if label.hasPrefix("ai.salesengine."){Text("Keep if independently verified").tag("keep")}
                        }
                    }
                    ForEach((inventory["legacy_roots"] as? [String:String] ?? [:]).keys.sorted(),id:\.self){key in
                        Text(verbatim:(inventory["legacy_roots"] as? [String:String])?[key] ?? "").font(.caption).textSelection(.enabled)
                    }
                    ForEach(extraRoots,id:\.self){p in Text(verbatim:p).font(.caption)}
                    Button("Select another exact legacy data folder"){
                        if let p=pick(directory:true),!extraRoots.contains(p){extraRoots.append(p)}
                    }.disabled(extraRoots.count>=8)
                    Button("Prepare controlled migration"){
                        let req:[String:Any]=["primary_config":primaryConfig,"secondary_config":secondaryConfig,"primary_publisher":primaryPublisher,
                            "primary_bot":["token":firstToken,"owner":firstOwner,"agent":firstAgent],
                            "secondary_bot":["token":secondToken,"owner":secondOwner,"agent":secondAgent],
                            "operator_config":selectedConfig,"services":dispositions,"extra_roots":extraRoots]
                        firstToken="";secondToken=""
                        perform{migration=try await KelvinZeroRuntime.call("prepare",req);try await refreshMigration();message="Plan prepared. Review actual tests before stopping legacy services."}
                    }.buttonStyle(.borderedProminent).disabled(!canPrepare)
                }
            }
            if !digest.isEmpty && phase != "rolled_back" {
                Section("Acceptance evidence") {
                    Picker("Stage",selection:$evidenceStage){Text("Before switch").tag("pre");Text("Worker ready").tag("live");Text("After switch").tag("post")}
                        .onChange(of:evidenceStage){_,_ in evidenceKey="";evidencePath="";evidenceNote=""}
                    ForEach(checks,id:\.self){name in row(name,completed.contains(name))}
                    Picker("Record an actual passed check",selection:$evidenceKey){
                        Text("Select a check").tag("")
                        ForEach(checks,id:\.self){Text($0).tag($0)}
                    }
                    file("Select local evidence file",value:evidencePath){evidencePath=$0}
                    TextField("Describe observed result (at least 24 characters)",text:$evidenceNote)
                    Button("Record passed check"){
                        let req=["stage":evidenceStage,"check":evidenceKey,"plan_digest":digest,"evidence_file":evidencePath,"note":evidenceNote]
                        perform{migration=try await KelvinZeroRuntime.call("attest",req);evidenceNote="";evidencePath="";message="Local evidence recorded, not an automatic certification."}
                    }.disabled(evidenceKey.isEmpty || evidencePath.isEmpty || evidenceNote.count<24)
                }
                Section("Controlled switch") {
                    Text("Run steps in order. Do not approve a check until the actual workflow succeeds. Retirement quarantines files; it never purges your backup.")
                        .font(.caption).foregroundStyle(.secondary)
                    SecureField("Encrypted backup passphrase (12+ characters)",text:$password)
                    ForEach(availableActions,id:\.self){a in
                        Button(commandTitle(a),role:a=="retire" || a=="rollback" ? .destructive : nil){command=a;confirm=true}
                            .disabled(["backup","activate","retire","restore-copy"].contains(a) && password.count<12)
                    }
                }
            }
        }.formStyle(.grouped)
    }
    private var integrations:some View {
        Form {
            Section("Existing model subscriptions") {
                ForEach(providers.indices,id:\.self){i in
                    let p=providers[i]
                    row((p["provider"] as? String ?? "Provider")+" — subscription login detected",p["subscription_login_present"] as? Bool == true)
                }
                Text("Existing Codex/Claude CLI logins are detected without reading credentials. If a provider is absent or signed out, use its official client to install or sign in. Actual model inference and account-specific tools still require verification.").font(.caption).foregroundStyle(.secondary)
                Button("Check providers"){perform{try await refresh()}}
            }
            Section("Local operator") {
                file("Choose reviewed config",value:selectedConfig){selectedConfig=$0}
                Button("Enroll configuration"){configConfirm=true}.disabled(model.device==nil || selectedConfig.isEmpty)
                Text("The operator only accepts typed, allowlisted workflows. Review and approval remain in Workstations.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Memory and schedules") {
                file("Reviewed import manifest",value:importPath){importPath=$0;importDigest="";importSummary=""}
                Button("Review import"){
                    perform{
                        guard let d=model.device?.id else{throw KelvinZeroRuntime.SetupError.denied}
                        let r=try await KelvinZeroRuntime.call("import-preview",["device":d,"manifest":importPath,"digest":""])
                        importDigest=r["digest"] as? String ?? ""
                        importSummary="\(r["memory_count"] ?? 0) memory entries · \(r["schedule_count"] ?? 0) disabled schedules"
                    }
                }.disabled(model.device==nil || importPath.isEmpty)
                if !importSummary.isEmpty{Text(verbatim:importSummary)}
                Button("Import reviewed entries"){importConfirm=true}.disabled(importDigest.isEmpty)
            }
            Section("Review schedules"){
                Button("Refresh schedules"){perform{try await refreshSchedules()}}.disabled(model.device==nil)
                Picker("Schedule",selection:$scheduleID){
                    Text("Select schedule").tag("")
                    ForEach(scheduleRows.indices,id:\.self){i in
                        let r=scheduleRows[i]
                        let id=r["id"] as? String ?? ""
                        Text(id+" · "+((r["enabled"] as? Int ?? 0)==1 ? "Enabled":"Disabled")).tag(id)
                    }
                }.onChange(of:scheduleID){_,_ in scheduleDigest="";scheduleReview=""}
                Button("Review selected schedule"){perform{
                    guard let d=model.device?.id else{throw KelvinZeroRuntime.SetupError.denied}
                    let r=try await KelvinZeroRuntime.call("schedule-review",["device":d,"id":scheduleID])
                    scheduleDigest=r["digest"] as? String ?? ""
                    let data=try JSONSerialization.data(withJSONObject:r["review"] ?? [:],options:[.prettyPrinted,.sortedKeys])
                    scheduleReview=String(decoding:data,as:UTF8.self)
                }}.disabled(scheduleID.isEmpty || model.device==nil)
                if !scheduleReview.isEmpty{Text(verbatim:scheduleReview).font(.system(.caption,design:.monospaced)).textSelection(.enabled)}
                Button("Enable reviewed schedule"){scheduleConfirm=true}.disabled(scheduleDigest.isEmpty)
                Button("Disable selected schedule",role:.destructive){perform{
                    guard let d=model.device?.id else{throw KelvinZeroRuntime.SetupError.denied}
                    _=try await KelvinZeroRuntime.call("schedule-disable",["device":d,"id":scheduleID])
                    scheduleDigest="";scheduleReview="";try await refreshSchedules()
                }}.disabled(scheduleID.isEmpty || model.device==nil)
            }
        }.formStyle(.grouped)
    }
    private var availableActions:[String] {
        switch phase{
        case "prepared":return ["pause"]
        case "pausing","paused":return ["pause","quiesce","rollback"]
        case "quiescing":return ["quiesce","rollback"]
        case "quiesced":return ["backup","rollback"]
        case "backed_up":return ["activate","restore-copy","rollback"]
        case "activating":return ["activate","rollback"]
        case "active":return ["resume","restore-copy","rollback"]
        case "resuming":return ["resume","rollback"]
        case "live":return ["retire","restore-copy","rollback"]
        case "retiring":return ["retire","rollback"]
        case "retired":return ["restore-copy","rollback"]
        case "rolling_back":return ["rollback"]
        default:return []
        }
    }
    private func commandTitle(_ c:String)->String {
        switch c{case "pause":return "Pause both publishers";case "quiesce":return "Drain and stop old services";case "backup":return "Create and verify encrypted backup";case "activate":return "Start Kelvin with claims paused";case "resume":return "Enable reviewed live services";case "retire":return "Quarantine legacy after acceptance";case "rollback":return "Roll back safely";case "restore-copy":return "Restore backup to a new folder";default:return c}
    }
    private func row(_ name:String,_ ok:Bool)->some View {
        HStack{Text(verbatim:name);Spacer();Image(systemName:ok ? "checkmark.circle.fill":"circle").foregroundStyle(ok ? Color.green:Color.secondary);Text(ok ? "Ready":"Not verified").font(.caption).foregroundStyle(.secondary)}
    }
    private func file(_ title:String,value:String,onPick:@escaping(String)->Void)->some View {
        HStack{VStack(alignment:.leading){Text(verbatim:title);if !value.isEmpty{Text(verbatim:URL(fileURLWithPath:value).lastPathComponent).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)}};Spacer()
            Button(value.isEmpty ? "Choose…":"Change…"){if let p=pick(){onPick(p)}}
        }
    }
    private func pick(directory:Bool=false)->String? {
        let p=NSOpenPanel();p.allowsMultipleSelection=false;p.canChooseDirectories=directory;p.canChooseFiles = !directory
        return p.runModal() == .OK ? p.url?.resolvingSymlinksInPath().path : nil
    }
    private func perform(_ work:@escaping @MainActor () async throws -> Void) {
        guard !busy else{return};busy=true;message=""
        Task {defer{busy=false};do{try await work()}catch{message=error.localizedDescription}}
    }
    private func request(_ type:String){perform{let ok=try await KelvinZeroRuntime.requestPermission(type);try await refresh();message=ok ? "Permission available." : "Confirm permission in macOS settings, then run the check again."}}
    private func refresh() async throws {
        service=KelvinZeroRuntime.serviceStatus()
        legacyDetected=await Task.detached(priority:.utility){KelvinZeroRuntime.legacyPresent()}.value
        if KelvinZeroRuntime.bundled && KelvinZeroRuntime.installedLocation {
            health=try await KelvinZeroRuntime.call("probe")
            try await refreshMigration()
        }
    }
    private func refreshSchedules() async throws {
        guard let d=model.device?.id else{throw KelvinZeroRuntime.SetupError.denied}
        scheduleRows=(try await KelvinZeroRuntime.call("schedule-list",["device":d]))["schedules"] as? [[String:Any]] ?? []
    }
    private func refreshMigration() async throws {migration=try await KelvinZeroRuntime.call("status")}
    private func executeCommand(){
        let p=password;password=""
        let req=["command":command,"plan_digest":digest,"password":p]
        perform{
            do {migration=try await KelvinZeroRuntime.call("action",req);message=(migration["restored_path"] as? String).map{"Verified restoration: "+$0} ?? ("Operation completed. Recorded phase: "+phase)}
            catch {try? await refreshMigration();throw error}
        }
    }
}
