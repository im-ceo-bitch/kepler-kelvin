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
        LearningSections(state:state).id(state.workspace)
        Section("Local skills · no AI quota") {
            Button("Enable task notifications") { Task { await state.enableTaskNotifications() } }
            Picker("Skill",selection:$kind) { Text("CSV reconciliation").tag(0); Text("GitHub Actions").tag(1); Text("Find contacts").tag(2) }
            if kind == 0 {
                Text("Select two UTF-8 CSV files with columns id,amount. Both must use the same currency. Files stay in the local encrypted task journal.").font(.footnote).foregroundStyle(.secondary)
                Button(LocalizedStringKey(left.isEmpty ? "Choose first CSV" : "Replace first CSV")) { leftFile = true; selecting = true }
                Button(LocalizedStringKey(right.isEmpty ? "Choose second CSV" : "Replace second CSV")) { leftFile = false; selecting = true }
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
            if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.secondary) }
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
                    if task.phase == .succeeded {
                        if let review = task.resultReview { Text("Your assessment: \(review.rawValue)").font(.caption) }
                        Menu("Review actual result") {
                            Button("Correct result") { Task { await state.reviewLocal(task,outcome:.correct) } }
                            Button("Incorrect result") { Task { await state.reviewLocal(task,outcome:.incorrect) } }
                            if task.resultReview != nil { Button("Clear assessment") { Task { await state.reviewLocal(task,outcome:nil) } } }
                        }
                    }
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


/// A native section of Activity, preserving the existing navigation and theme.
@MainActor private struct LearningSections: View {
    @ObservedObject var state: AppState
    @State private var name = ""
    @State private var operations: [LearningOperation] = [.trim]
    @State private var input = ""
    @State private var notice = ""
    @State private var saving = false
    @State private var selected: String? = nil
    @State private var actionTarget: LearnedRevision? = nil
    @State private var activating = false
    private var active: [LearnedRevision] { (state.skillLedger?.revisions ?? []).filter { $0.status == .active } }
    var body: some View {
        EvolutionSection(report:state.evolutionReport,name:$name,operations:$operations)
        trainingSection
        LearningExamplesSection(name:$name,operations:$operations).id(state.workspace)
        LearningHistorySection(ledger:state.skillLedger)
        versionSection
    }
    private var trainingSection: some View {
        Section("Learning · on device") {
            if let ledger = state.skillLedger {
                LabeledContent("Activated skills",value:String(active.count))
                LabeledContent("Verified executions",value:String(ledger.completedRuns))
                LabeledContent("Failed attempts",value:String(ledger.failedRuns))
            }
            Text("Compose an offline workflow. Kelvin records successful runs, verifies the operations and acquires a reusable candidate after execution. Two different successful inputs and your approval are required to activate it. Keep the first sample in the local journal until the second run has completed.").font(.footnote).foregroundStyle(.secondary)
            Menu("Use a tested workflow preset") {
                ForEach(LearningCatalog.presets) { preset in
                    Button(preset.id) { name = preset.id; operations = preset.operations }
                }
            }
            TextField("Skill name (e.g. clean-log)",text:$name).textInputAutocapitalization(.never).autocorrectionDisabled()
            ForEach(operations.indices,id:\.self) { index in
                Picker("Step \(index+1)",selection:Binding(get:{operations.indices.contains(index) ? operations[index] : .trim},set:{ if operations.indices.contains(index) { operations[index] = $0 } })) {
                    ForEach(LearningOperation.allCases,id:\.self) { operation in Text(LocalizedStringKey(operation.rawValue)).tag(operation) }
                }
            }
            HStack {
                Button("Add step") { if operations.count < LearningPlan.maxSteps { operations.append(.trim) } }.disabled(operations.count >= LearningPlan.maxSteps)
                Spacer()
                Button("Remove last step") { if operations.count > 1 { operations.removeLast() } }.disabled(operations.count <= 1)
            }.buttonStyle(.borderless)
            TextField("Local input",text:$input,axis:.vertical).lineLimit(2...8)
            Button("Prepare training run") { train() }.disabled(saving || name.isEmpty || state.workspace == nil)
            if !active.isEmpty {
                Picker("Learned skill",selection:$selected) {
                    Text("Choose skill").tag(String?.none)
                    ForEach(active) { revision in Text(revision.plan.name + " v" + String(revision.version)).tag(Optional(revision.plan.name)) }
                }
                Button("Prepare reuse with input above") { reuse() }.disabled(saving || selected == nil)
            }
            if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.secondary) }
        }
    }
    private var versionSection: some View {
        Section("Acquired skill versions") {
            ForEach((state.skillLedger?.revisions ?? []).reversed()) { revision in
                VStack(alignment:.leading,spacing:6) {
                    Text("\(revision.plan.name) · v\(revision.version)").font(.headline)
                    Text(revision.plan.description).font(.caption).foregroundStyle(.secondary)
                    Text("\(revision.status.rawValue) · \(revision.evidence.count)/2 examples · \(revision.fixtureCount) operation checks · \(revision.replayCount) reuses").font(.caption).foregroundStyle(.secondary)
                    if [.candidate,.retired].contains(revision.status) && revision.evidence.count == 2 {
                        Button(LocalizedStringKey(revision.status == .retired ? "Restore this version" : "Activate verified skill")) { activating = true; actionTarget = revision }
                    }
                    if revision.status != .revoked { Button("Revoke version",role:.destructive) { activating = false; actionTarget = revision } }
                }
            }
            if state.skillLedger?.revisions.isEmpty != false { Text("No acquired skills yet").foregroundStyle(.secondary) }
        }
        .confirmationDialog(activating ? "Activate this version?" : "Revoke this version?",isPresented:Binding(get:{actionTarget != nil},set:{if !$0 { actionTarget = nil }})) {
            Button(LocalizedStringKey(activating ? "Activate" : "Revoke"),role:activating ? nil : .destructive) {
                if let revision = actionTarget, let w = state.workspace { let enable = activating; Task { await state.changeLearned(revision,workspace:w,activate:enable) } }; actionTarget = nil
            }
            Button("Cancel",role:.cancel) { actionTarget = nil }
        }
    }
    private func train() {
        guard let w = state.workspace, let plan = try? LearningPlan(name:name,operations:operations) else { notice = "Use lowercase ASCII letters, digits and hyphens; start with a letter."; return }
        saving = true; let sample = input
        Task { let ok = await state.prepareLocal(.learning(plan:plan,input:sample,revision:nil),workspace:w); notice = ok ? "Review and approve the task in the journal below." : "Task was not saved."; if ok { input = "" }; saving = false }
    }
    private func reuse() {
        guard let selected, let w = state.workspace else { return }; saving = true; let sample = input
        Task { let ok = await state.prepareLearned(selected,input:sample,workspace:w); notice = ok ? "Review and approve the learned task below." : "Skill is unavailable or the input was rejected."; if ok { input = "" }; saving = false }
    }
}


/// Examples remain transient. Only the selected operation list enters the training form.
@MainActor private struct LearningExamplesSection: View {
    @Binding var name: String
    @Binding var operations: [LearningOperation]
    @State private var first = ""
    @State private var firstExpected = ""
    @State private var second = ""
    @State private var secondExpected = ""
    @State private var check = ""
    @State private var checkExpected = ""
    @State private var candidates: [LearningPlan] = []
    @State private var searching = false
    @State private var notice = ""
    @State private var worker: Task<Void,Never>?
    var body: some View {
        Section("Learn from examples · offline") {
            Text("Supply two input/output examples and a third independent example for validation. Kelvin searches its compiled operations for matching workflows. Review a suggested workflow before training it. Examples are not sent to a model or saved by this form.").font(.footnote).foregroundStyle(.secondary)
            TextField("Example 1 input",text:$first,axis:.vertical)
            TextField("Example 1 expected output",text:$firstExpected,axis:.vertical)
            TextField("Example 2 input",text:$second,axis:.vertical)
            TextField("Example 2 expected output",text:$secondExpected,axis:.vertical)
            TextField("Validation input",text:$check,axis:.vertical)
            TextField("Validation expected output",text:$checkExpected,axis:.vertical)
            Button(LocalizedStringKey(searching ? "Searching…" : "Find matching workflows")) { search() }.disabled(searching || name.isEmpty)
            if searching { Button("Stop") { worker?.cancel() } }
            if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.secondary) }
            ForEach(candidates,id:\.description) { plan in
                Button("Use " + plan.description) {
                    operations = plan.operations; candidates = []; notice = "Workflow selected above. Test it with two fresh approved inputs."
                }.disabled(searching)
            }
        }
        .onDisappear { worker?.cancel() }
    }
    private func search() {
        let skillName = name
        let samples: [LearningInference.Example] = [.init(input:first,expected:firstExpected),.init(input:second,expected:secondExpected)]
        let validation = LearningInference.Example(input:check,expected:checkExpected)
        candidates = []; notice = ""; searching = true
        worker = Task {
            let computation = Task.detached(priority:.userInitiated) { try LearningInference.candidates(name:skillName,training:samples,holdout:validation) }
            do {
                let result = try await withTaskCancellationHandler(operation:{try await computation.value},onCancel:{computation.cancel()})
                try Task.checkCancellation()
                if name == skillName {
                    candidates = result
                    notice = result.isEmpty ? "No matching one- or two-step workflow. Use the manual builder for other tasks." : "Matching workflows found: \(result.count). These match your examples, not all possible inputs."
                } else { notice = "Skill name changed. Search again." }
            } catch is CancellationError { notice = "Search stopped." }
            catch { notice = "Examples must be distinct and no larger than 2 KB each." }
            searching = false; worker = nil
        }
    }
}


@MainActor private struct LearningHistorySection: View {
    let ledger: LearningLedger?
    var body: some View {
        Section("Local experience · recent attempts") {
            Text("Execution metadata only. A successful GitHub observation does not prove that the build succeeded. No external model replies count as verified experience.").font(.footnote).foregroundStyle(.secondary)
            ForEach(Array((ledger?.experiences ?? []).suffix(20).reversed())) { event in
                VStack(alignment:.leading,spacing:4) {
                    Text(event.kind.rawValue + " · " + event.outcome.rawValue)
                    Text("Attempt \(event.attempt) · \(event.durationMilliseconds) ms · \(event.endedAt.formatted(date:.abbreviated,time:.shortened))").font(.caption).foregroundStyle(.secondary)
                }
            }
            if ledger?.experiences.isEmpty != false { Text("No execution experience yet").foregroundStyle(.secondary) }
        }
    }
}


@MainActor private struct EvolutionSection: View {
    let report: EvolutionReport?
    @Binding var name: String
    @Binding var operations: [LearningOperation]
    var body: some View {
        Section("Evolution · local recommendations") {
            if let report {
                LabeledContent("Active skills",value:String(report.activeSkills))
                LabeledContent("Candidates ready for review",value:String(report.readyCandidates))
                LabeledContent("Successful offline attempts (recent)",value:String(report.successfulOfflineAttempts))
                LabeledContent("Failed offline attempts (recent)",value:String(report.failedOfflineAttempts))
                LabeledContent("Rejected local results",value:String(report.userRejectedLocalResults))
                LabeledContent("GitHub observations",value:String(report.githubObservations))
                LabeledContent("GitHub observations with non-success",value:String(report.githubObservationsWithNonSuccess))
                LabeledContent("Usable taught intents",value:"\(report.usableIntentCount)/\(report.learnedIntentCount)")
                LabeledContent("Remote replies awaiting review",value:String(report.remoteRepliesUnverified))
                LabeledContent("Remote outcomes you confirmed",value:String(report.remoteOutcomesUserConfirmed))
                LabeledContent("Remote outcomes you rejected",value:String(report.remoteOutcomesUserRejected))
                LabeledContent("Uncertain remote tasks",value:String(report.remoteUncertain))
                Text("Teach an intent with /bind skill-name, then a new line and the phrase. /route followed by the phrase and input on separate lines prepares the reviewed skill. /intents lists bindings. User assessments are not independent verification.").font(.footnote).foregroundStyle(.secondary)
                Text("Recommendations use retained execution evidence, not a simulated intelligence score. An improved workflow must be trained and approved like any other new version.").font(.footnote).foregroundStyle(.secondary)
                ForEach(report.reviewSuggestions,id:\.self) { tip in Text(tip).font(.footnote) }
                ForEach(report.suggestions) { proposal in
                    VStack(alignment:.leading,spacing:6) {
                        Text(proposal.plan.name + " · v" + String(proposal.sourceVersion)).font(.headline)
                        Text("\(proposal.sampleInferred ? "Sample-inferred alternative" : "Repeated normalization reduction") · \(proposal.removedSteps) fewer steps · \(proposal.verifiedSamples) replay samples matched.").font(.caption).foregroundStyle(.secondary)
                        Button("Review optimized workflow") { name = proposal.plan.name; operations = proposal.plan.operations }
                    }
                }
                if report.suggestions.isEmpty { Text("No verified optimization suggestions yet.").foregroundStyle(.secondary) }
            } else { Text("Local evaluation unavailable or in progress.").foregroundStyle(.secondary) }
        }
    }
}
