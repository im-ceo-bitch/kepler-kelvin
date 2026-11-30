import SwiftUI
import UniformTypeIdentifiers

/// Native controls for the existing Activity screen. No independent navigation or design system.
@MainActor struct LocalTaskSections: View {
    @ObservedObject var state: AppState
    @State private var kind = 0
    @State private var left = ""
    @State private var right = ""
    @State private var owner = ""
    @State private var repo = ""
    @State private var sha = ""
    @State private var token = ""
    @State private var contact = ""
    @State private var selecting = false
    @State private var leftFile = true
    @State private var notice = ""
    @State private var saving = false
    @State private var deleting: LocalTask?
    var body: some View {
        Section("Local skills · no AI quota") {
            Button("Enable task notifications") { Task { await state.enableTaskNotifications() } }
            Picker("Skill",selection:$kind) { Text("CSV reconciliation").tag(0); Text("GitHub Actions").tag(1); Text("Find contacts").tag(2) }
            if kind == 0 {
                Text("Select two UTF-8 CSV files with columns id,amount. Both must use the same currency. Files stay in the local encrypted task journal.").font(.footnote).foregroundStyle(.secondary)
                Button(left.isEmpty ? "Choose first CSV" : "Replace first CSV") { leftFile = true; selecting = true }
                Button(right.isEmpty ? "Choose second CSV" : "Replace second CSV") { leftFile = false; selecting = true }
                Button("Prepare reconciliation") { let skill = LocalSkill.reconcile(left:left,right:right); prepare(skill) }.disabled(left.isEmpty || right.isEmpty || saving)
            } else if kind == 1 {
                TextField("Repository owner",text:$owner).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Repository name",text:$repo).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("Full commit SHA",text:$sha).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Fine-grained GitHub token (Actions read)",text:$token)
                Button("Save GitHub access") { let value = token; token = ""; Task { await state.saveGitHub(value) } }.disabled(token.isEmpty)
                Button("Remove local GitHub access",role:.destructive) { Task { await state.revokeGitHub() } }
                Button("Prepare workflow check") { prepare(.githubStatus(owner:owner,repository:repo,sha:sha)) }.disabled(owner.isEmpty || repo.isEmpty || sha.isEmpty || saving)
            }
            if kind == 2 { TextField("Contact name",text:$contact); Text("After approval, Kelvin requests Contacts access. Results remain in the local journal.").font(.footnote).foregroundStyle(.secondary); Button("Prepare search") { prepare(.contacts(name:contact)) }.disabled(contact.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || saving) }
            if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
        }
        .fileImporter(isPresented:$selecting,allowedContentTypes:[.commaSeparatedText,.plainText]) { result in
            do {
                let url = try result.get(); let scope = url.startAccessingSecurityScopedResource(); defer { if scope { url.stopAccessingSecurityScopedResource() } }
                let handle = try FileHandle(forReadingFrom:url); defer { try? handle.close() }
                let bytes = try handle.read(upToCount:500_001) ?? Data(); guard bytes.count <= 500_000, let text = String(data:bytes,encoding:.utf8) else { throw KelvinError.invalidInput }
                _ = try LocalSkillExecutor.csv(text); if leftFile { left = text } else { right = text }; notice = "CSV accepted"
            } catch { notice = "File rejected: expected UTF-8 id,amount CSV within 500 KB." }
        }
        Section("Local task journal") {
            ForEach(state.localTasks) { task in
                VStack(alignment:.leading,spacing:8) {
                    Text(task.skill.title); Text(task.skill.detail).font(.caption).foregroundStyle(.secondary); Text("\(task.phase.rawValue) · attempt \(task.attempt)/3").font(.caption).foregroundStyle(.secondary)
                    if let result = task.result { Text(result).textSelection(.enabled) }
                    if task.phase == .awaitingApproval { Button("Approve and run") { control(task,"approve") } }
                    if [.running,.queued].contains(task.phase) { Button("Pause") { control(task,"pause") } }
                    if [.paused,.interrupted,.failed].contains(task.phase),task.attempt < 3 { Button("Resume / retry") { control(task,"resume") } }
                    if [.awaitingApproval,.queued,.running,.paused,.interrupted,.failed].contains(task.phase) { Button("Cancel",role:.destructive) { control(task,"cancel") } }
                    if [.succeeded,.failed,.cancelled,.interrupted,.paused].contains(task.phase) { Button("Delete local task and input",role:.destructive) { deleting = task } }
                }
            }
            if state.localTasks.isEmpty { Text("No local tasks in this workspace").foregroundStyle(.secondary) }
        }
        .confirmationDialog("Delete task and its stored inputs?",isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting = nil }})) {
            Button("Delete",role:.destructive) { if let task = deleting { Task { await state.deleteLocal(task) } }; deleting = nil }
            Button("Cancel",role:.cancel) { deleting = nil }
        }
    }
    private func prepare(_ skill: LocalSkill) { saving = true; Task { let ok = await state.prepareLocal(skill); if ok { left = ""; right = ""; notice = "Review the task below before execution." } else { notice = "Task was not saved. Review the parameters and local storage." }; saving = false } }
    private func control(_ task:LocalTask,_ action:String) { Task { await state.controlLocal(task,action:action) } }
}
