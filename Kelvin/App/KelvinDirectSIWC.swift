import SwiftUI
import UIKit

struct KelvinDirectSIWCFailure: LocalizedError {
    let error: PassChatGPTError
    var errorDescription: String? { error.diagnostic ?? error.code }
}

@MainActor struct KelvinDirectSIWCCard: View {
    let workspace: UUID?
    let selectedModel: String?
    let enabled: Bool
    let select: (String) -> Void
    @State private var status = PassChatGPTStatus(state: "unknown", code: "NOT_CHECKED", models: [])
    @State private var choice = ""
    @State private var diagnostic = ""
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var confirmDisconnect = false
    @State private var confirmConnect = false
    private var account: PassSIWCAccount { .shared }
    private var busy: Bool { job != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "circle.hexagongrid.fill").font(.system(size: 30, weight: .medium)).frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 4) {
                    Text("ChatGPT").font(.title3.weight(.semibold))
                    if status.verified { Label("Verified", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green) }
                    else if busy { Text("Connecting securely…").font(.caption).foregroundStyle(.secondary) }
                    else { Text(account.connected ? "Account saved · test required" : "Sign in with your ChatGPT account").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            LabeledContent("Connection", value: "Direct · iPhone / iPad").font(.subheadline)
            if let email = account.email { LabeledContent("Account", value: email).font(.subheadline) }
            Text("No Mac, gateway or API key required. Access and limits depend on your ChatGPT plan and eligibility.").font(.caption).foregroundStyle(.secondary)
            if !account.connected {
                KelvinPrimaryButton(title: "Continue with ChatGPT") { confirmConnect = true }.disabled(!enabled || busy)
            } else {
                if !status.models.isEmpty {
                    Picker("Model", selection: $choice) { ForEach(status.models, id: \.self) { model in Text(String(model.dropFirst(7))).tag(model) } }.pickerStyle(.menu).disabled(busy || !enabled)
                }
                Button("Check connection & models") { run(.verify) }.kelvinGlass().disabled(!enabled || busy)
                if let model = status.confirmedModel, model == choice {
                    KelvinPrimaryButton(title: selectedModel == "direct/" + model ? "Selected for text chat" : "Use in Kelvin chat") { select(model) }.disabled(!enabled || busy)
                }
                Button("Disconnect direct account", role: .destructive) { confirmDisconnect = true }.font(.subheadline).disabled(!enabled || busy)
            }
            if busy { ProgressView(); Button("Cancel", role: .cancel) { stop() }.kelvinGlass() }
            if !diagnostic.isEmpty {
                Text(diagnostic).font(.caption.monospaced()).textSelection(.enabled)
                Button("Copy diagnostics") { UIPasteboard.general.string = diagnostic }.font(.caption).kelvinGlass()
            }
            Text("Only the current text is sent to OpenAI. No Vault, memory, tools or automatic paid fallback. Existing Mac credentials are separate.").font(.caption).foregroundStyle(.secondary)
        }.padding(16).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20))
            .task(id: workspace) { stop(); refresh() }
            .onDisappear { stop() }
            .confirmationDialog("Connect ChatGPT directly?", isPresented: $confirmConnect, titleVisibility: .visible) {
                Button("Continue securely") { run(.signIn) }; Button("Cancel", role: .cancel) {}
            } message: { Text("Sign in only on the official OpenAI page. This creates a separate local Kelvin authorization, not a copy of Spyder or Mac credentials.") }
            .confirmationDialog("Disconnect direct account?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Disconnect", role: .destructive) { run(.signOut) }; Button("Cancel", role: .cancel) {}
            } message: { Text("Remove this device's direct Kelvin credential. Existing conversations, providers and the Mac connection remain unchanged. Selected direct routes require reconnection.") }
    }
    private enum Operation { case signIn, verify, signOut }
    private func refresh() {
        status = account.status()
        if !status.models.contains(choice) { choice = status.model ?? status.models.first ?? "" }
    }
    private func stop() { generation = UUID(); job?.cancel(); job = nil; account.cancelLogin(); refresh() }
    private func run(_ operation: Operation) {
        guard enabled, workspace != nil, !busy else { return }
        let id = UUID(); generation = id; diagnostic = ""
        job = Task { @MainActor in
            defer { if generation == id { job = nil; refresh() } }
            do {
                switch operation {
                case .signIn:
                    try await AppleVault.authorizeManagement(); try Task.checkCancellation()
                    _ = try await account.signIn()
                case .verify:
                    _ = try await account.verify(preferred: choice.isEmpty ? nil : choice)
                case .signOut:
                    try await AppleVault.authorizeManagement(); try Task.checkCancellation()
                    try await account.signOut()
                }
            } catch is CancellationError { }
            catch {
                guard generation == id, !Task.isCancelled else { return }
                diagnostic = (error as? PassChatGPTError).map { $0.diagnostic ?? $0.code } ?? "OPERATION_NOT_AUTHORIZED"
            }
        }
    }
}
