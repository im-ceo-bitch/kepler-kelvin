import SwiftUI
import DesktopCore

// Local-only owner actions. No new HTTP endpoint for approvals or file access.
@MainActor struct CreateEngineeringJob: View {
    @ObservedObject var model:StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var repo=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("kepler-kelvin").path
    @State private var goal=""
    @State private var designer=""
    @State private var developer=""
    @State private var device=""
    @State private var devices:[RuntimeDevice]=[]
    @State private var files=""
    @State private var route="[{\"name\":\"launch\",\"taps\":[]}]"
    @State private var iterations=2
    @State private var authorized=false
    @State private var busy=false
    @State private var notice=""
    private var agents:[Agent] { model.bots.filter { $0.state=="ready" && !$0.busy } }
    private var valid:Bool { authorized && !repo.isEmpty && !goal.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !designer.isEmpty && !developer.isEmpty && designer != developer && !device.isEmpty && !files.isEmpty }
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Text("New engineering workflow").font(.title2.weight(.semibold))
            Text("Select a dedicated test simulator, trusted repository and exact UI files. Changes stay in a separate Git worktree.").foregroundStyle(.secondary)
            Form {
                TextField("Repository",text:$repo)
                TextField("Goal",text:$goal)
                Picker("Designer",selection:$designer) { Text("Select").tag(""); ForEach(agents) { Text($0.name).tag($0.id) } }
                Picker("Developer",selection:$developer) { Text("Select").tag(""); ForEach(agents) { Text($0.name).tag($0.id) } }
                Picker("iPhone Simulator",selection:$device) { Text("Select").tag(""); ForEach(devices) { Text($0.name).tag($0.id) } }
                Button("Refresh simulators") { Task { await loadDevices() } }.disabled(busy)
                VStack(alignment:.leading) { Text("Allowed Swift files · one relative path per line (1–6)"); TextEditor(text:$files).font(.system(.body,design:.monospaced)).frame(height:74).border(Color.secondary.opacity(0.25)) }
                VStack(alignment:.leading) { Text("Checkpoints JSON · optional taps require idb"); TextEditor(text:$route).font(.system(.caption,design:.monospaced)).frame(height:66).border(Color.secondary.opacity(0.25)) }
                Stepper("Correction rounds: \(iterations)",value:$iterations,in:1...3)
                Toggle("I authorize test builds and sending selected simulator screenshots and source to the existing ChatGPT provider.",isOn:$authorized)
            }
            if !notice.isEmpty { Text(notice).foregroundStyle(.secondary).textSelection(.enabled) }
            HStack { Spacer(); Button("Cancel") { dismiss() }.disabled(busy); Button(busy ? "Working…":"Create workflow") { Task { await create() } }.buttonStyle(.borderedProminent).disabled(!valid || busy) }
        }.padding(24).frame(width:640,height:640).task { await loadDevices() }.interactiveDismissDisabled(busy)
    }
    private func loadDevices() async {
        guard !busy else { return }; busy=true; defer { busy=false }
        let r=await LocalRuntime.run("devices")
        devices=r.devices ?? []; notice=r.ok ? "" : (r.error ?? "Simulator unavailable")
    }
    private func create() async {
        guard valid && !busy else { return }; busy=true; defer { busy=false }
        let fields=["repo":repo,"goal":goal,"designer":designer,"developer":developer,"udid":device,"files":files,"route":route,"iterations":String(iterations),"authorized":"yes"]
        let r=await LocalRuntime.run("create-job",fields:fields)
        if r.ok { await model.refresh(); dismiss() } else { notice=r.error ?? "Workflow not created" }
    }
}
@MainActor struct ReviewEngineeringPatch: View {
    @ObservedObject var model:StudioModel
    let job:Job
    @Environment(\.dismiss) private var dismiss
    @State private var diff=""
    @State private var sha=""
    @State private var notice=""
    @State private var approved=false
    @State private var busy=true
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Review exact changes").font(.title2.weight(.semibold))
            Text("Approve only the shown plan. A changed plan or source is rejected. Build and release remain separate.").foregroundStyle(.secondary)
            ScrollView { Text(diff.isEmpty ? "No verified preview" : diff).font(.system(.caption,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }.frame(maxHeight:.infinity)
            if !notice.isEmpty { Text(notice).textSelection(.enabled) }
            Toggle("I have reviewed this exact diff and authorize the candidate test build.",isOn:$approved)
            HStack { Spacer(); Button("Cancel") { dismiss() }.disabled(busy); Button("Approve plan") { Task { await approve() } }.buttonStyle(.borderedProminent).disabled(busy || !approved || sha.isEmpty) }
        }.padding(24).frame(width:760,height:560).task { await load() }.interactiveDismissDisabled(busy)
    }
    private func load() async { let r=await LocalRuntime.run("review",fields:["id":job.id]); diff=r.diff ?? ""; sha=r.sha256 ?? ""; notice=r.ok ? "" : (r.error ?? "Preview unavailable"); busy=false }
    private func approve() async {
        guard approved && !sha.isEmpty && !busy else { return }; busy=true; defer { busy=false }
        let r=await LocalRuntime.run("approve",fields:["id":job.id,"sha256":sha,"authorized":"yes"])
        if r.ok { await model.refresh(); dismiss() } else { notice=r.error ?? "Approval refused" }
    }
}
