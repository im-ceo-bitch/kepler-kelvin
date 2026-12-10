import SwiftUI
import SpyderCore

struct SpyderPersonalIdentityView: View {
    @Environment(\.scenePhase) private var phase
    @State private var phrase = ""
    @State private var generated = ""
    @State private var certificate: PersonalDeviceCertificate?
    @State private var status = ""
    @State private var busy = false
    @State private var testOnly = false
    @State private var pairing: PersonalPairingSession?
    @State private var response = ""
    @State private var approval: PersonalPairingApproval?
    @State private var confirmation = ""
    @State private var job: Task<Void, Never>?
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 16) {
            Label("Spyder ID", systemImage: "fingerprint").font(.largeTitle.weight(.semibold))
            Text("One identity for Kelvin and Spyder Wallet. Local enrollment only. Network recovery and shared Vault are not connected yet.").foregroundStyle(.secondary)
            Text("Development build: use a test-only recovery phrase. Do not enter a wallet with real funds before an independent security audit.").font(.footnote.weight(.semibold))
            if let certificate {
                NavigationLink { PersonalStorageView(role: .kelvin, domain: .vault) } label: { Label("Shared Vault · test", systemImage: "lock.shield") }
                Label("Local identity verified", systemImage: "checkmark.shield")
                Text(certificate.identityID).font(.footnote.monospaced()).textSelection(.enabled)
            } else {
                Toggle("I am using a test-only identity", isOn: $testOnly)
                Button("Unlock existing Spyder ID") { unlock() }.buttonStyle(.bordered)
                if let pairing {
                    Text("Connect from Spyder Wallet").font(.headline)
                    Text("Scan the request in Wallet on another device, or copy it on this iPhone and switch apps. Compare the verification code manually.").font(.footnote)
                    PersonalPairingCodeView(code: pairing.requestCode)
                    Text(pairing.verificationCode).font(.title3.monospaced()).textSelection(.enabled)
                    PersonalPairingImportView(prefix: "SPP1-RES:") { response = $0 }
                    TextField("SPP1-RES:…", text: $response, axis: .vertical).textFieldStyle(.roundedBorder)
                        .onChange(of: response) { _, _ in approval = nil; confirmation = "" }
                    Button("Inspect encrypted response") {
                        do { approval = try pairing.inspect(responseCode: response); status = "" }
                        catch { approval = nil; status = error.localizedDescription }
                    }.buttonStyle(.bordered).disabled(response.isEmpty)
                    if let approval {
                        Text("Identity: " + approval.identityID).font(.footnote.monospaced())
                        Text("Compare the confirmation code on Wallet with the code below. Enter it from the Wallet screen, not from a message sent by someone else.").font(.footnote)
                        Text(approval.confirmationCode).font(.title3.monospaced())
                        TextField("Confirmation from Wallet", text: $confirmation).textFieldStyle(.roundedBorder)
                        Button("Connect identity") { installPairing(approval) }.buttonStyle(.borderedProminent).disabled(confirmation.count != 16 || !testOnly)
                    }
                    Button("Cancel pairing") { clearPairing() }.buttonStyle(.bordered)
                } else {
                    Button("Connect from Spyder Wallet") {
                        do { pairing = try PersonalPairingSession(); generated = ""; phrase = ""; status = "" }
                        catch { status = error.localizedDescription }
                    }.buttonStyle(.bordered).disabled(!testOnly)
                }
                if pairing == nil {
                if generated.isEmpty {
                    Button("Create Spyder ID (24 words)") {
                        do { generated = try PersonalIdentity.generatePhrase(); phrase = ""; status = "" }
                        catch { status = error.localizedDescription }
                    }.buttonStyle(.bordered).disabled(!testOnly)
                } else {
                    Text("Write all 24 words offline. Never share them. Re-enter the entire phrase below to confirm.").font(.footnote)
                    Text(generated).font(.body.monospaced()).privacySensitive()
                    Button("Cancel creation") { generated = ""; phrase = "" }.buttonStyle(.bordered)
                }
                SecureField("24-word recovery phrase", text: $phrase)
                    #if os(iOS)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().textContentType(nil)
                    #endif
                    .textFieldStyle(.roundedBorder).privacySensitive()
                Button(LocalizedStringKey(generated.isEmpty ? "Continue with Spyder ID" : "Confirm & create")) { enroll() }
                    .buttonStyle(.borderedProminent).disabled(busy || phrase.isEmpty || !testOnly)
                }
            }
            if !status.isEmpty { Text(LocalizedStringKey(status)).font(.footnote).foregroundStyle(.secondary) }
            Text("Existing Kelvin memory, accounts and services are not replaced. The recovery phrase is never saved in Kelvin’s local identity credential; no financial signing key is stored here.").font(.footnote).foregroundStyle(.secondary)
        }.padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity) }
        .disabled(busy).privacySensitive()
        .overlay { if phase != .active { Rectangle().fill(.background).ignoresSafeArea() } }
        .onChange(of: phase) { _, value in
            if value == .background { suspendPairing() }
            if value == .active, pairing?.isExpired == true { reset(); status = "Pairing expired. Start again." }
        }
        .onDisappear { reset() }
    }
    private func suspendPairing() {
        // Keep only the short-lived in-memory receiver keys across an explicit app switch.
        // No recovery phrase, approval or response survives backgrounding.
        guard let pairing, !pairing.isExpired, !busy else { reset(); return }
        job?.cancel(); job = nil; generated = ""; phrase = ""; certificate = nil; status = ""
        response = ""; approval = nil; confirmation = ""
    }
    private func reset() { job?.cancel(); job = nil; busy = false; testOnly = false; generated = ""; phrase = ""; certificate = nil; status = ""; clearPairing() }
    private func clearPairing() { pairing = nil; response = ""; approval = nil; confirmation = "" }
    private func installPairing(_ value: PersonalPairingApproval) {
        guard testOnly, pairing != nil else { return }
        let code = confirmation.uppercased()
        busy = true; status = ""
        job = Task { @MainActor in
            defer { if !Task.isCancelled { busy = false } }
            do {
                let cert = try await value.install(confirmedCode: code)
                guard !Task.isCancelled else { return }
                certificate = cert; clearPairing(); status = "Local identity connected. Network recovery is not active."
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
    private func unlock() {
        busy = true; status = ""
        job = Task { @MainActor in
            defer { if !Task.isCancelled { busy = false } }
            do {
                let value = try await Task.detached { try PersonalIdentityStore.unlock(role: .kelvin) }.value
                guard !Task.isCancelled else { return }; certificate = value
                if value == nil { status = "No local Spyder ID. Create or restore using your 24 words." }
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
    private func enroll() {
        let submitted: String
        do {
            submitted = try PersonalIdentity.canonicalPhrase(phrase)
            if !generated.isEmpty && submitted != generated { status = "Recovery phrase does not match."; phrase = ""; return }
        } catch { status = error.localizedDescription; phrase = ""; return }
        phrase = ""; generated = ""; busy = true; status = ""
        job = Task { @MainActor in
            defer { if !Task.isCancelled { busy = false } }
            do {
                let value = try await PersonalIdentityStore.enroll(phrase: submitted, role: .kelvin)
                guard !Task.isCancelled else { return }; certificate = value; status = "Local identity connected."
            } catch { if !Task.isCancelled { status = error.localizedDescription } }
        }
    }
}
