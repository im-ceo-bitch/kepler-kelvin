import SwiftUI
import AppKit
import DesktopCore

@main @MainActor struct KelvinDesktopApp:App {
    @StateObject private var model=StudioModel()
    var body:some Scene {
        Window("Kelvin",id:"main") { StudioWindow(model:model).frame(minWidth:880,minHeight:610).task { model.startPolling() } }.defaultSize(width:1060,height:720)
        MenuBarExtra { StudioMenu(model:model) } label: { Image(systemName:model.online ? "circle.inset.filled":"circle.dashed") }
    }
}
@MainActor struct StudioMenu:View {
    @ObservedObject var model:StudioModel
    @Environment(\.openWindow) private var openWindow
    var body:some View {
        Text(model.online ? "Kelvin · Studio connected" : "Kelvin · not connected")
        Button("Open Kelvin") { openWindow(id:"main"); NSApp.activate(ignoringOtherApps:true) }
        Toggle("Floating agents",isOn:$model.floating).disabled(model.pairing==nil)
        Button("Show all floating agents") { model.revealAll() }.disabled(model.pairing==nil)
        Divider()
        Text("\(model.bots.filter(\.busy).count) working · \(model.jobs.count) jobs")
        Text("Closing Kelvin does not stop the Mac worker.")
        Button("Quit Kelvin interface") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
private enum Page:String,CaseIterable,Identifiable {
    case agents="Agents", engineering="Engineering", connections="Connections"
    var id:String { rawValue }
    var icon:String { switch self { case .agents: return "person.2"; case .engineering: return "hammer"; case .connections: return "link" } }
}
@MainActor struct StudioWindow:View {
    @ObservedObject var model:StudioModel
    @State private var page:Page = .agents
    @State private var showSpyderIdentity = false
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:18) {
                Text("kelvin.").font(.system(size:24,weight:.semibold,design:.rounded)).tracking(-1.2)
                Picker("Workspace",selection:$page) { ForEach(Page.allCases) { p in Label(p.rawValue,systemImage:p.icon).tag(p) } }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:350)
                Spacer()
                Label(model.online ? "Studio online":"Offline",systemImage:model.online ? "circle.fill":"circle.dashed").font(.caption).foregroundStyle(model.online ? Color.green:Color.secondary)
                Button { showSpyderIdentity = true } label: { Image(systemName: "fingerprint") }.help("Spyder ID")
                Button { model.floating.toggle() } label: { Image(systemName:model.floating ? "person.crop.circle.fill":"person.crop.circle") }.help("Toggle floating agents").disabled(model.pairing==nil)
                Button { model.webNotice=""; model.webGeneration=UUID(); Task { await model.refresh() } } label: { Image(systemName:"arrow.clockwise") }.help("Reconnect / refresh").disabled(model.refreshing || model.controlling)
            }.padding(14).background(.bar)
            Divider()
            if !model.notice.isEmpty {
                HStack { Text(model.notice).font(.callout).textSelection(.enabled); Spacer(); Button { model.notice="" } label:{ Image(systemName:"xmark") }.buttonStyle(.borderless) }.padding(10).background(.quaternary)
            }
            if model.pairing==nil || page == .connections { Connections(model:model,onConnected:{ page = .agents }) }
            else if page == .engineering { EngineeringPage(model:model) }
            else if let pair=model.pairing {
                VStack(spacing:0) {
                    if !model.webNotice.isEmpty { Text(model.webNotice).font(.caption).padding(8) }
                    AgentsWeb(pairing:pair,notice:$model.webNotice).id(model.webGeneration)
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .sheet(isPresented: $showSpyderIdentity) { VStack { HStack { Spacer(); Button("Done") { showSpyderIdentity = false } }.padding(); NavigationStack { SpyderPersonalIdentityView() } }.frame(minWidth: 500, minHeight: 440) }
    }
}
@MainActor struct Connections:View {
    @ObservedObject var model:StudioModel
    let onConnected:()->Void
    @State private var address=""
    @State private var code=""
    @State private var connecting=false
    @State private var forget=false
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:20) {
                Text("Your intelligence, on this Mac.").font(.largeTitle.weight(.semibold))
                Text("Connect the existing OpenClaw. Kelvin includes its own Studio service and Agents interface; it never installs OpenClaw or requests provider login.").foregroundStyle(.secondary)
                Button(model.localStarting ? "Starting local Studio…" : "Connect to local OpenClaw") {
                    let submitted=code; code=""
                    Task { if await model.setupLocal(code:submitted) { onConnected() } }
                }.buttonStyle(.borderedProminent).disabled(model.localStarting || connecting)
                Text("Uses the existing private Tailscale route. No new tunnel, provider test or configuration migration.").font(.caption).foregroundStyle(.secondary)
                if let pair=model.pairing {
                    Label(pair.origin.absoluteString,systemImage:"lock.shield").textSelection(.enabled)
                    Button("Copy iPhone pairing code") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(pair.token,forType:.string) }
                    Text("Paste the private code into Kelvin on your iPhone; do not share it.").font(.caption).foregroundStyle(.secondary)
                    Toggle("Floating agents on desktop",isOn:$model.floating)
                    Button("Reveal hidden agents") { model.revealAll() }
                    Button("Forget this Mac’s pairing",role:.destructive) { forget=true }.disabled(model.controlling)
                } else {
                    TextField("Private HTTPS origin",text:$address).textFieldStyle(.roundedBorder)
                    SecureField("Agents pairing code",text:$code).textFieldStyle(.roundedBorder)
                    Button(connecting ? "Connecting…":"Connect Kelvin") {
                        connecting=true; let submitted=code; code=""
                        Task { if await model.connect(origin:address,token:submitted) { onConnected() }; connecting=false }
                    }.buttonStyle(.borderedProminent).disabled(connecting || address.isEmpty || code.isEmpty)
                    Text("Enter the dedicated 64-character Studio code, not a provider token. Do not use a public endpoint.").font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                Text("Runtime stays independent").font(.headline)
                Text("Existing OpenClaw, Telegram and the local engineering worker remain separate. The app starts only its own local Studio service. Existing OpenClaw and Telegram remain independent. Closing this window does not stop jobs.").foregroundStyle(.secondary)
            }.frame(maxWidth:560,alignment:.leading).padding(36).frame(maxWidth:.infinity)
        }.confirmationDialog("Forget pairing on this Mac?",isPresented:$forget) { Button("Forget",role:.destructive) { model.forget(); code="" } } message:{ Text("This does not revoke the server code or stop existing jobs.") }
    }
}
@MainActor struct EngineeringPage:View {
    @ObservedObject var model:StudioModel
    @State private var stopJob:Job?
    @State private var showStop=false
    @State private var createJob=false
    @State private var reviewJob:Job?
    var body:some View {
        HSplitView {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Text("Engineering").font(.largeTitle.weight(.semibold))
                    Text("Local workflows · Designer → Developer → Review").font(.callout).foregroundStyle(.secondary)
                    Label(model.online ? (model.workerWatching ? "Watch worker running" : "Watch worker not detected") : "Worker status unknown",systemImage:"gearshape.2").font(.caption).foregroundStyle(.secondary)
                    if !model.online { Text("Offline — last known state. Controls disabled.").foregroundStyle(.secondary) }
                    if model.online && model.localReady && !model.workerWatching { Button("Start local engineering worker") { Task { await model.startLocalWorker() } }.disabled(model.localStarting) }
                    if model.localReady { Button("New workflow") { createJob=true }.buttonStyle(.borderedProminent).disabled(!model.online || model.localStarting) }
                    if model.jobs.isEmpty { Text("No workflows yet. Connect the local Studio to prepare a workflow.").foregroundStyle(.secondary).padding(.vertical,12) }
                    ForEach(model.jobs) { job in
                        VStack(alignment:.leading,spacing:9) {
                            Text(job.goal).font(.headline).lineLimit(3)
                            Text("\(name(job.designer)) → \(name(job.developer))").font(.caption)
                            Text("\(job.label) · \(job.stage) · Round \(job.iteration+1)").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            if !job.note.isEmpty { Text(job.note).font(.caption).foregroundStyle(.secondary) }
                            if job.reviewRequired { Text("Inspect and approve the exact diff locally before build.").font(.caption); if model.localReady { Button("Review patch") { reviewJob=job }.disabled(disabled) } }
                            if job.paused && model.localReady && !job.stopRequested { Button("Resume") { Task { let r=await LocalRuntime.run("resume",fields:["id":job.id]); model.notice=r.ok ? "Resumed. Start when ready." : (r.error ?? "Resume refused"); await model.refresh() } }.disabled(disabled) }
                            HStack {
                                Button("Report") { Task { await model.report(job.id) } }.disabled(!model.online || model.controlling)
                                if job.canStart { Button("Start") { Task { await model.control(.start,job:job) } }.buttonStyle(.borderedProminent).disabled(disabled || !model.workerWatching) }
                                if job.canControl {
                                    Button("Pause") { Task { await model.control(.pause,job:job) } }.disabled(disabled || job.paused)
                                    Button("Stop",role:.destructive) { stopJob=job; showStop=true }.disabled(disabled)
                                }
                            }
                        }.padding(14).frame(maxWidth:.infinity,alignment:.leading).background(.quaternary,in:RoundedRectangle(cornerRadius:14))
                    }
                }.padding(24)
            }.frame(minWidth:350,idealWidth:450)
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    Text("Visual review").font(.title2.weight(.semibold))
                    if let detail=model.details {
                        Text(detail.job.goal).font(.headline)
                        Text("Report snapshot · refresh after new iterations").font(.caption).foregroundStyle(.secondary)
                        Button("Reload report") { Task { await model.report(detail.job.id) } }.disabled(!model.online || model.controlling)
                        ForEach(detail.reports,id:\.iteration) { report in
                            Text("Round \(report.iteration+1)").font(.headline)
                            ForEach(Array(report.checkpoints.enumerated()),id:\.offset) { _,cp in
                                VStack(alignment:.leading,spacing:6) {
                                    Text(cp.checkpoint).font(.headline); Text(cp.summary)
                                    ForEach(Array(cp.issues.enumerated()),id:\.offset) { _,issue in
                                        Text("\(issue.severity.uppercased()) · \(issue.observation)").font(.callout.weight(.medium))
                                        Text("Expected: \(issue.expected)").font(.callout).foregroundStyle(.secondary)
                                    }
                                }.padding(12).frame(maxWidth:.infinity,alignment:.leading).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
                            }
                        }
                        if let plan=detail.plan { Text("Proposed changes").font(.headline); Text(plan.summary); ForEach(plan.files,id:\.self) { Text($0).font(.caption.monospaced()) } }
                        Text("Screenshots, source and exact diff stay in the local private job directory. Approve / Resume locally from the workflow controls.").font(.caption).foregroundStyle(.secondary)
                    } else { Text("Select a workflow report to review its observations and proposed changes.").foregroundStyle(.secondary) }
                }.padding(24).frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
            }.frame(minWidth:330)
        }.sheet(isPresented:$createJob) { CreateEngineeringJob(model:model) }.sheet(item:$reviewJob) { job in ReviewEngineeringPatch(model:model,job:job) }.confirmationDialog("Request workflow stop?",isPresented:$showStop,titleVisibility:.visible) {
            Button("Request Stop",role:.destructive) { if let job=stopJob { Task { await model.control(.stop,job:job) } }; stopJob=nil }
            Button("Cancel",role:.cancel) { stopJob=nil }
        } message:{ Text("The worker must process the stop request. Files and logs are retained.") }
    }
    var disabled:Bool { !model.online || model.controlling || model.refreshing }
    func name(_ id:String)->String { model.bots.first(where:{$0.id==id})?.name ?? id }
}
