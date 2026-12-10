import SwiftUI
import UIKit
import SpyderIdentityKit

private struct KelvinSpyderChallengeRequest: Encodable {
    let identity_id: String, device_key: String
    let role: IdentityRole
}
struct KelvinSpyderService<Reply: Decodable>: SpyderSessionService {
    let token: String?
    func challenge(identity: String, device: String, role: IdentityRole) async throws -> IdentityChallenge {
        try await KelvinCloudAPI.post("spyder/challenge", KelvinSpyderChallengeRequest(identity_id: identity, device_key: device, role: role), token: token)
    }
    func exchange(proof: IdentitySessionProof) async throws -> Reply {
        try await KelvinCloudAPI.post("spyder/exchange", proof, token: token)
    }
}
struct KelvinSpyderLink: Decodable { let identity_id: String? }
struct KelvinSpyderStatus: Decodable { let configured: Bool; let chain_id: String; let genesis_hash: String }

enum KelvinSpyderConfiguration {
    static func data() throws -> Data {
        guard SpyderKelvinClient.nativeAvailable,
              let url = Bundle.main.url(forResource: "SpyderIdentityNetwork", withExtension: "json") else { throw SpyderKelvinError.unavailable }
        let data = try Data(contentsOf: url)
        if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], root["enabled"] as? Bool == false { throw SpyderKelvinError.unavailable }
        return data
    }
    static func client() throws -> SpyderKelvinClient { try SpyderKelvinClient(trustedConfiguration: data()) }
}

@MainActor struct KelvinSpyderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var identity: KelvinIdentity
    @State private var client: SpyderKelvinClient?
    @State private var phrase = ""
    @State private var savedPhrase = false
    @State private var recovering = false
    @State private var resumeCreation = false
    @State private var recoveryWords = ""
    @State private var recoveryConsent = false
    @State private var name = ""
    @State private var working = false
    @State private var notice = ""
    @State private var linkedID: String?
    @State private var domain: String?
    @State private var pairingKey: String?
    @State private var certificateJSON = ""
    let linking: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Spyder ID", systemImage: "fingerprint").font(.title2.weight(.semibold))
                    Text("Identity only. No wallet, balance or financial transactions.").font(.footnote).foregroundStyle(.secondary)
                    if (try? KelvinSpyderConfiguration.data()) == nil {
                        Text("Spyder Identity is not available on this build. Google and Apple sign-in remain available.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let linkedID {
                    Section("Linked identity") {
                        Text(linkedID).font(.caption.monospaced()).textSelection(.enabled)
                        if let domain { LabeledContent("Spyder domain", value: domain) }
                        Button("Verify profile") { run { let c = try await readyClient(); let p = try await c.profile(expectedIdentity: linkedID); domain = p.domain; notice = "Verified at height \(p.height)" } }
                    }
                }
                if recovering {
                    recoverySection
                } else if phrase.isEmpty {
                    Section {
                        Button(linking ? "Link trusted Spyder device" : "Continue with Spyder ID") { run { try await signIn(try await readyClient()) } }
                        if linkedID == nil {
                            Button("Create new Spyder ID") { run { let c = try await readyClient(); phrase = try await c.generateNewPhrase(); savedPhrase = false; pairingKey = nil } }
                        }
                        Button("Recover Kelvin-created Spyder ID") { recoveryWords = ""; recoveryConsent = false; resumeCreation = false; recovering = true; pairingKey = nil }
                        if linkedID == nil {
                            Button("Resume interrupted registration") { recoveryWords = ""; recoveryConsent = false; resumeCreation = true; recovering = true; pairingKey = nil }
                        }
                        Button("Synchronize Identity Network") { run { let c = try await readyClient(); let p = try await c.synchronize(); notice = "Verified \(p.verifiedHeight) / \(p.advertisedHeight). Continue if synchronization is incomplete." } }
                        Button("Connect from trusted device") { run { let c = try await readyClient(); pairingKey = try await c.prepareTrustedDevice() } }
                    } footer: { Text("Existing identity: enroll this device with a trusted Spyder app. Do not enter your wallet recovery phrase in Kelvin.") }
                    if let pairingKey {
                        Section("Pair this device") {
                            Text(pairingKey).font(.caption.monospaced()).textSelection(.enabled)
                            Button("Copy public device key") { UIPasteboard.general.string = pairingKey }
                            Text("Use a trusted Spyder app to register this public key with role kelvin and export its signed device certificate. No private key or recovery phrase is needed here.").font(.footnote)
                            TextEditor(text: $certificateJSON).frame(minHeight: 100).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button("Verify certificate and continue") { run {
                                let c = try await readyClient()
                                try await c.acceptTrustedCertificate(Data(certificateJSON.utf8), expectedIdentity: linkedID)
                                certificateJSON = ""; pairingKey = nil
                                try await signIn(c)
                            } }.disabled(certificateJSON.isEmpty)
                        }
                    }
                } else {
                    Section("New identity recovery phrase") {
                        Text(phrase).font(.body.monospaced()).privacySensitive()
                        Text("Write the 24 words offline. Anyone with these words can control the identity and potentially derived financial keys. Kelvin does not save the phrase.").font(.footnote)
                        Toggle("I have saved the recovery words offline", isOn: $savedPhrase)
                    }
                    Section("Public name (optional)") {
                        TextField("username.spyder", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    Section {
                        Button("Register / check finality") { run {
                            let c = try await readyClient()
                            let requested = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            let p = try await c.advanceNewIdentity(phrase: phrase, name: requested.isEmpty ? nil : requested)
                            domain = p.domain
                            try await signIn(c)
                        } }.disabled(!savedPhrase)
                    } footer: { Text("Registration and device enrollment are separate, free blockchain operations. Continue after each operation is finalized.") }
                }
                if working { ProgressView() }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            }
            .disabled(working)
            .navigationTitle(linking ? "Spyder account" : "Spyder ID")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(working) } }
            .interactiveDismissDisabled(working || !phrase.isEmpty)
            .task { if linking, let token = identity.session?.token { do { let link: KelvinSpyderLink = try await KelvinCloudAPI.request("spyder/profile", token: token); linkedID = link.identity_id } catch { notice = error.localizedDescription } } }
            .onDisappear { phrase = ""; recoveryWords = ""; recoveryConsent = false; certificateJSON = "" }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background && !working {
                    phrase = ""; savedPhrase = false; recoveryWords = ""; recoveryConsent = false
                }
            }
        }
    }
    private var recoverySection: some View {
        Section(resumeCreation ? "Resume registration" : "Restore identity") {
            if resumeCreation { Text("Only use words from a registration you started in Kelvin. If it was not finalized, this can register the identity now.").font(.footnote) }
            Text("Use the 24 words saved when creating your Spyder ID in Kelvin. Prefer trusted-device enrollment for an existing wallet. These words are a master secret that may also control financial keys elsewhere. They are processed locally and never saved or uploaded by Kelvin.").font(.footnote)
            SecureField("24 recovery words", text: $recoveryWords)
                .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
            Toggle("I understand the recovery words are sensitive", isOn: $recoveryConsent)
            Button(resumeCreation ? "Resume / check finality" : "Restore / check finality") { run {
                let c = try await readyClient()
                let p = try await c.advanceNewIdentity(phrase: recoveryWords, name: nil, recovery: !resumeCreation, expectedIdentity: linkedID)
                recoveryWords = ""; recovering = false; recoveryConsent = false; domain = p.domain
                try await signIn(c)
            } }.disabled(!recoveryConsent || recoveryWords.isEmpty)
            Button("Cancel recovery", role: .cancel) { recoveryWords = ""; recoveryConsent = false; recovering = false }
        }
    }
    private func readyClient() async throws -> SpyderKelvinClient {
        if let client { return client }
        let c = try KelvinSpyderConfiguration.client()
        let status: KelvinSpyderStatus = try await KelvinCloudAPI.request("spyder/status")
        guard status.configured,
              let root = try JSONSerialization.jsonObject(with: KelvinSpyderConfiguration.data()) as? [String: Any],
              let anchor = root["anchor"] as? [String: Any],
              anchor["chain_id"] as? String == status.chain_id,
              anchor["genesis_hash"] as? String == status.genesis_hash else { throw SpyderKelvinError.unavailable }
        client = c; return c
    }
    private func signIn(_ c: SpyderKelvinClient) async throws {
        if linking {
            guard let token = identity.session?.token else { throw KelvinError.denied }
            let result = try await c.signIn(service: KelvinSpyderService<KelvinCloudAPI.ResultOK>(token: token), expectedIdentity: linkedID)
            guard result.ok else { throw KelvinError.denied }
            let link: KelvinSpyderLink = try await KelvinCloudAPI.request("spyder/profile", token: token)
            linkedID = link.identity_id; phrase = ""; notice = "Spyder ID linked. Your Kelvin account and chats are unchanged."
        } else {
            let session = try await c.signIn(service: KelvinSpyderService<KelvinSession>(token: nil))
            try identity.acceptSpyder(session); phrase = ""; dismiss()
        }
    }
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working else { return }; working = true; notice = ""
        Task { defer { working = false }; do { try await action() } catch let IdentitySyncFailure.needsSynchronization(progress) {
            notice = "Verified \(progress.verifiedHeight) / \(progress.advertisedHeight). Continue to synchronize."
        } catch { notice = error.localizedDescription } }
    }
}
