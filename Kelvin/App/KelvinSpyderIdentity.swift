import SwiftUI
import UIKit
import Security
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
    static var issue: String? {
        guard SpyderKelvinClient.nativeAvailable else { return "Spyder Light Node is missing from this build." }
        guard let url = Bundle.main.url(forResource: "SpyderIdentityNetwork", withExtension: "json"),
              let bytes = try? Data(contentsOf: url), let root = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any], root["enabled"] as? Bool == true else { return "Spyder Identity network has not been provisioned." }
        return nil
    }
    static func data() throws -> Data {
        guard issue == nil,
              let url = Bundle.main.url(forResource: "SpyderIdentityNetwork", withExtension: "json") else { throw SpyderKelvinError.unavailable }
        let data = try Data(contentsOf: url)
        if let root = try JSONSerialization.jsonObject(with: data) as? [String: Any], root["enabled"] as? Bool == false { throw SpyderKelvinError.unavailable }
        return data
    }
    static func client() throws -> SpyderKelvinClient { try SpyderKelvinClient(trustedConfiguration: data()) }
    static func forgetLocalDevice() throws {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.spyder.identitykit.v1.com.kelvin.ac.kelvin"]
        let result = SecItemDelete(q as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw KelvinError.denied }
    }
}

@MainActor struct KelvinSpyderSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var identity: KelvinIdentity
    @State private var client: SpyderKelvinClient?
    @State private var phrase = ""
    @State private var savedPhrase = false
    @State private var verificationPositions: [Int] = []
    @State private var verificationAnswers = ["", "", ""]
    @State private var forgetDevice = false
    @State private var recovering = false
    @State private var resumeCreation = false
    @State private var recoveryWords = ""
    @State private var recoveryConsent = false
    @State private var name = ""
    @State private var working = false
    @State private var notice = ""
    @State private var linkedID: String?
    @State private var domain: String?
    @State private var profileHeight: UInt64?
    @State private var verifiedDevice: String?
    @State private var newDomain = ""
    @State private var domainPhrase = ""
    @State private var domainConsent = false
    @State private var confirmDomain = false
    @State private var pairingKey: String?
    @State private var certificateJSON = ""
    let linking: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Label("Spyder ID", systemImage: "fingerprint").font(.title2.weight(.semibold))
                    Text("Identity only. No wallet, balance or financial transactions.").font(.footnote).foregroundStyle(.secondary)
                    if let issue = KelvinSpyderConfiguration.issue {
                        Text(LocalizedStringKey(issue)).font(.footnote).foregroundStyle(.secondary)
                        Text("Google and Apple sign-in remain available.").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if linking { KelvinLegalLinks() }
                if let linkedID {
                    Section("Linked identity") {
                        Text(verbatim: linkedID).environment(\.layoutDirection, .leftToRight).font(.caption.monospaced()).textSelection(.enabled)
                        if let profileHeight {
                            LabeledContent("Spyder domain", value: domain ?? KelvinLanguage.text("Not registered"))
                            LabeledContent("Verified height", value: String(profileHeight))
                        }
                        if let verifiedDevice { Text(verbatim: verifiedDevice).environment(\.layoutDirection, .leftToRight).font(.caption.monospaced()).textSelection(.enabled) }
                        Button("Verify profile") { run { try await refreshProfile(linkedID) } }
                    }
                }
                if linking, let linkedID, profileHeight != nil, !recovering, phrase.isEmpty {
                    domainSection(linkedID)
                }
                if recovering {
                    recoverySection
                } else if phrase.isEmpty {
                    Section {
                        Button(LocalizedStringKey(linking ? "Link trusted Spyder device" : "Continue with Spyder ID")) { run { try await signIn(try await readyClient()) } }
                        if linkedID == nil {
                            Button("Create new Spyder ID") { run { let c = try await readyClient(); phrase = try await c.generateNewPhrase(); savedPhrase = false; verificationPositions = Array((0..<24).shuffled().prefix(3)).sorted(); verificationAnswers = ["", "", ""]; pairingKey = nil } }
                        }
                        Button("Recover Kelvin-created Spyder ID") { recoveryWords = ""; recoveryConsent = false; resumeCreation = false; recovering = true; pairingKey = nil }
                        if linkedID == nil {
                            Button("Resume interrupted registration") { recoveryWords = ""; recoveryConsent = false; resumeCreation = true; recovering = true; pairingKey = nil }
                        }
                        Button("Synchronize Identity Network") { run { let c = try await readyClient(); let p = try await c.synchronize(); notice = KelvinLanguage.format("Verified %@ / %@. Continue if synchronization is incomplete.", String(p.verifiedHeight), String(p.advertisedHeight)) } }
                        Button("Connect from trusted device") { run { let c = try await readyClient(); pairingKey = try await c.prepareTrustedDevice() } }
                        if !linking { Button("Forget local Spyder device", role: .destructive) { forgetDevice = true } }
                    } footer: { Text("Existing identity: enroll this device with a trusted Spyder app. Do not enter your wallet recovery phrase in Kelvin.") }
                    if let publicPairingKey = pairingKey {
                        Section("Pair this device") {
                            Text(verbatim: publicPairingKey).environment(\.layoutDirection, .leftToRight).font(.caption.monospaced()).textSelection(.enabled)
                            Button("Copy public device key") { UIPasteboard.general.string = publicPairingKey }
                            Text("Use a trusted Spyder app to register this public key with role kelvin and export its signed device certificate. No private key or recovery phrase is needed here.").font(.footnote)
                            TextEditor(text: $certificateJSON).frame(minHeight: 100).textInputAutocapitalization(.never).autocorrectionDisabled()
                            Button("Verify certificate and continue") { run {
                                let c = try await readyClient()
                                try await c.acceptTrustedCertificate(Data(certificateJSON.utf8), expectedIdentity: linkedID)
                                certificateJSON = ""; self.pairingKey = nil
                                try await signIn(c)
                            } }.disabled(certificateJSON.isEmpty)
                        }
                    }
                } else {
                    Section("New identity recovery phrase") {
                        if !savedPhrase { Text(verbatim: phrase).environment(\.layoutDirection, .leftToRight).font(.body.monospaced()).privacySensitive() }
                        Text("Write the 24 words offline. Anyone with these words can control the identity and potentially derived financial keys. Kelvin does not save the phrase.").font(.footnote)
                        Toggle("I have saved the recovery words offline", isOn: $savedPhrase)
                        if savedPhrase {
                            Text("Confirm three recovery words before registering.").font(.footnote)
                            ForEach(Array(verificationPositions.enumerated()), id: \.offset) { entry in
                                SecureField("Word \(entry.element + 1)", text: Binding(
                                    get: { verificationAnswers.indices.contains(entry.offset) ? verificationAnswers[entry.offset] : "" },
                                    set: { if verificationPositions.indices.contains(entry.offset), verificationPositions[entry.offset] == entry.element, verificationAnswers.indices.contains(entry.offset) { verificationAnswers[entry.offset] = $0 } }
                                ))
                                    .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
                            }
                        }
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
                        } }.disabled(!phraseConfirmed)
                    } footer: { Text("Registration and device enrollment are separate, free blockchain operations. Continue after each operation is finalized.") }
                }
                if working { ProgressView() }
                if !notice.isEmpty { Text(notice).font(.footnote).foregroundStyle(.secondary) }
            }
            .disabled(working)
            .confirmationDialog("Forget local Spyder device?", isPresented: $forgetDevice, titleVisibility: .visible) {
                Button("Forget this device", role: .destructive) { run {
                    try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
                    try KelvinSpyderConfiguration.forgetLocalDevice()
                    client = nil; pairingKey = nil; certificateJSON = ""; notice = KelvinLanguage.text("Local device forgotten. Restore with your recovery words or a trusted device.")
                } }
                Button("Cancel", role: .cancel) {}
            } message: { Text("This removes only the Kelvin device credential. It does not revoke the device on-chain or delete your Spyder ID. You need recovery words or a trusted device to reconnect.") }

            .navigationTitle(LocalizedStringKey(linking ? "Spyder account" : "Spyder ID"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() }.disabled(working) } }
            .interactiveDismissDisabled(working || !phrase.isEmpty)
            .task { if linking, let token = identity.session?.token { do { let link: KelvinSpyderLink = try await KelvinCloudAPI.request("spyder/profile", token: token); linkedID = link.identity_id } catch { notice = error.localizedDescription } } }
            .onDisappear { clearSensitiveInput(); certificateJSON = "" }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background && !working {
                    clearSensitiveInput()
                }
            }
        }
    }
    private var phraseConfirmed: Bool {
        let words = phrase.split(whereSeparator: \.isWhitespace).map(String.init)
        return savedPhrase && words.count == 24 && verificationPositions.count == 3 && verificationAnswers.count == 3 && verificationPositions.allSatisfy({ words.indices.contains($0) }) && verificationPositions.enumerated().allSatisfy { index, position in
            words[position] == verificationAnswers[index].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }
    private func clearSensitiveInput() {
        phrase = ""; savedPhrase = false; verificationPositions = []; verificationAnswers = ["", "", ""]
        recoveryWords = ""; recoveryConsent = false; domainPhrase = ""; domainConsent = false
    }
    private func refreshProfile(_ linkedID: String) async throws {
        profileHeight = nil; verifiedDevice = nil; domain = nil
        let c = try await readyClient()
        let p = try await c.profile(expectedIdentity: linkedID)
        domain = p.domain; verifiedDevice = p.deviceID; profileHeight = p.height
        notice = KelvinLanguage.format("Verified at height %@", String(p.height))
    }
    private func domainSection(_ linkedID: String) -> some View {
        Section("Spyder domain") {
            TextField("username.spyder", text: $newDomain).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Check name") { run {
                let c = try await readyClient()
                let label = try IdentityWire.label(newDomain) + ".spyder"
                if let owner = try await c.lookupDomain(label) {
                    notice = KelvinLanguage.text(owner.identityID == linkedID ? "This name belongs to your identity." : "Name is already assigned.")
                } else { notice = KelvinLanguage.text("No active owner found. Consensus must still accept the claim or rename.") }
            } }
            Text("For an identity created in Kelvin only. If you use Wallet, change your name there and refresh this profile. Never enter a Wallet recovery phrase here.").font(.footnote)
            SecureField("Kelvin recovery words", text: $domainPhrase).environment(\.layoutDirection, .leftToRight).privacySensitive().textInputAutocapitalization(.never).autocorrectionDisabled()
            Toggle("This identity was created in Kelvin", isOn: $domainConsent)
            Button(LocalizedStringKey(domain == nil ? "Register domain" : "Change domain")) { confirmDomain = true }
                .disabled(!domainConsent || domainPhrase.isEmpty || newDomain.isEmpty)
        }.confirmationDialog("Confirm public name change", isPresented: $confirmDomain, titleVisibility: .visible) {
            Button("Submit signed name operation") { run {
                let words = domainPhrase; domainPhrase = ""; domainConsent = false
                let c = try await readyClient()
                _ = try await c.changeDomain(expectedIdentity: linkedID, expectedDomain: domain, name: newDomain, phrase: words)
                profileHeight = nil; notice = KelvinLanguage.text("Submitted. Verify profile after finality; the previous name is not changed locally.")
            } }
            Button("Cancel", role: .cancel) { domainPhrase = ""; domainConsent = false }
        } message: { Text("A rename retires the previous name. The network enforces its cooldown and name limits. This is not a financial operation.") }
    }
    private var recoverySection: some View {
        Section(LocalizedStringKey(resumeCreation ? "Resume registration" : "Restore identity")) {
            if resumeCreation { Text("Only use words from a registration you started in Kelvin. If it was not finalized, this can register the identity now.").font(.footnote) }
            Text("Use the 24 words saved when creating your Spyder ID in Kelvin. Prefer trusted-device enrollment for an existing wallet. These words are a master secret that may also control financial keys elsewhere. They are processed locally and never saved or uploaded by Kelvin.").font(.footnote)
            SecureField("24 recovery words", text: $recoveryWords).environment(\.layoutDirection, .leftToRight)
                .textInputAutocapitalization(.never).autocorrectionDisabled().privacySensitive()
            Toggle("I understand the recovery words are sensitive", isOn: $recoveryConsent)
            Button(LocalizedStringKey(resumeCreation ? "Resume / check finality" : "Restore / check finality")) { run {
                let c = try await readyClient()
                let p = try await c.advanceNewIdentity(phrase: recoveryWords, name: nil, recovery: !resumeCreation, expectedIdentity: linkedID)
                recoveryWords = ""; recovering = false; recoveryConsent = false; domain = p.domain
                try await signIn(c)
            } }.disabled(!recoveryConsent || recoveryWords.isEmpty)
            Button("Cancel recovery", role: .cancel) { recoveryWords = ""; recoveryConsent = false; recovering = false }
        }
    }
    private func readyClient() async throws -> SpyderKelvinClient {
        let c = try client ?? KelvinSpyderConfiguration.client()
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
            linkedID = link.identity_id; clearSensitiveInput(); profileHeight = nil; notice = KelvinLanguage.text("Spyder ID linked. Your Kelvin account and chats are unchanged.")
        } else {
            guard identity.legalConsent else { throw KelvinError.denied }
            let session = try await c.signIn(service: KelvinSpyderService<KelvinSession>(token: nil))
            try identity.acceptSpyder(session); clearSensitiveInput(); dismiss()
        }
    }
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !working, linking || identity.legalConsent else { return }; working = true; notice = ""
        Task { defer { working = false; if scenePhase == .background { clearSensitiveInput() } }; do { try await action() } catch let IdentitySyncFailure.needsSynchronization(progress) {
            notice = KelvinLanguage.format("Verified %@ / %@. Continue to synchronize.", String(progress.verifiedHeight), String(progress.advertisedHeight))
        } catch SpyderKelvinError.awaitingFinality { notice = KelvinLanguage.text("Operation submitted. Continue after network finality; your identity has not yet been signed in.") }
        catch { notice = error.localizedDescription } }
    }
}
