"""Exercise the real provider callbacks with synthetic Apple inputs and effect recorders.

The stand-ins below exercise control flow only. They do not check Apple signatures,
biometrics, WebAuthn interoperability, CloudKit, real cryptography or Safari delivery.
"""
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1] / "Kelvin/AutoFill"


def portable_source():
    store = (ROOT / "DeviceLogins.swift").read_text()
    provider = (ROOT / "Provider.swift").read_text()
    key = (ROOT / "Passkey.swift").read_text()

    def cut(text, start, end):
        begin = text.index(start)
        return text[begin:text.index(end, begin)]

    return "".join([
        "import Foundation\n",
        cut(store, "enum LoginFailure:", "    var identities:"), "}\n",
        cut(store, "struct LoginArchive:", "// Interprocess exclusion"),
        cut(key, "enum KelvinPasskeyError:", "    @MainActor\n    init(request:"),
        # Only the incoming AS request conversion is substituted.
        """init(request: ASPasskeyCredentialRequest) throws {
            try self.init(rp: "example.test", user: "demo", handle: Data([1]),
                          hash: Data(count: 32), allowsES256: true, excludedIDs: [])
        }\n""",
        cut(key, "    func make(in archive:", "extension DeviceLogin {"),
        EDGES,
        cut(provider, "private func siteText(", "private func accountText("),
        cut(provider, "@MainActor final class Provider:", "    override func viewDidLoad()"),
        CONTROLS,
        cut(provider, "    private func reset()", "    private func problem(").replace("@objc ", ""),
        cut(provider, "    private func start(label:", "    private func confirm("),
        provider[provider.index("    private func indexed("):],
        DRIVER,
    ])


EDGES = r'''
struct SymmetricKey {}
enum ASCredentialRequestType { case passkeyRegistration, passkeyAssertion, password }
protocol ASCredentialRequest { var type: ASCredentialRequestType { get } }
struct ASPasskeyCredentialRequest: ASCredentialRequest { var type: ASCredentialRequestType = .passkeyRegistration }
struct ASCredentialServiceIdentifier {
    enum Kind { case domain, URL, other }
    var type: Kind = .domain
    var identifier = "example.test"
}
struct ASSavePasswordRequest {
    enum Event { case generatedPasswordFilled, userInitiated, formDidDisappear }
    struct Credential { var user = "demo"; var password = "test" }
    var serviceIdentifier = ASCredentialServiceIdentifier()
    var sessionID = String(repeating: "a", count: 32)
    var credential = Credential()
    let event: Event
}
struct ASPasskeyRegistrationCredential {
    let relyingParty: String, clientDataHash: Data, credentialID: Data, attestationObject: Data
}
// Fixed non-secret byte fixtures; no cryptographic algorithm is exercised here.
typealias OSStatus = Int32
let errSecParam: Int32 = -1, errSecSuccess: Int32 = 0, kSecRandomDefault = 0
func SecRandomCopyBytes(_ source: Int, _ count: Int, _ p: UnsafeMutableRawPointer) -> OSStatus {
    p.initializeMemory(as: UInt8.self, repeating: 7, count: count)
    return errSecSuccess
}
enum SHA256 { static func hash(data: Data) -> Data { data.count == 32 ? data : Data(count: 32) } }
enum P256 { enum Signing { struct PrivateKey {
    init(compactRepresentable: Bool) {}
    init(derRepresentation: Data) throws {}
    let derRepresentation = Data([1])
    var publicKey: Self { self }
    let x963Representation = Data([4]) + Data(count: 64)
}}}

@MainActor enum Effects {
    enum Fault { case none, backup, lease, proof, write, index, revokedAfterWrite }
    static var fault = Fault.none
    static var log = [String]()
    static var archive = LoginArchive()
    static var generation = Data([1])
    static var loaded = false
    static func reset(_ condition: Fault = .none) {
        fault = condition; log = []; archive = LoginArchive(); generation = Data([1]); loaded = false
    }
}
@MainActor enum DeviceLogins {
    static func offMain<T>(_ body: () throws -> T) async throws -> T { try body() }
    static func active() throws -> Data { Effects.generation }
    static func owner(_ lease: Data) throws -> String { String(repeating: "a", count: 64) }
    static func unlock(_ owner: String, create: Bool) async throws -> SymmetricKey {
        precondition(!create); return SymmetricKey()
    }
    static func load(_ scope: String, key: SymmetricKey, lease: Data) async throws -> LoginArchive { Effects.loaded = true; return Effects.archive }
    static func current(_ snapshot: LoginArchive, scope: String, lease: Data) async throws {
        guard Effects.archive.revision == snapshot.revision, Effects.generation == lease else { throw LoginFailure.changed }
    }
    static func commit(_ next: LoginArchive, scope: String, key: SymmetricKey, lease: Data) async throws -> LoginArchive {
        try await current(next, scope: scope, lease: lease)
        try next.validate(previous: Effects.archive)
        Effects.log.append("write")
        if Effects.fault == .write { throw LoginFailure.unavailable }
        Effects.archive = next; Effects.archive.revision = UUID(); Effects.archive.needsDraftCleanup = false
        if Effects.fault == .revokedAfterWrite { Effects.generation = Data([0]) }
        return Effects.archive
    }
    static func refreshIndex(_ snapshot: LoginArchive, scope: String, lease: Data) async throws {
        try await current(snapshot, scope: scope, lease: lease)
        Effects.log.append("index")
        if Effects.fault == .index { throw LoginFailure.unavailable }
    }
}
@MainActor enum KelvinPasskeyBackup {
    static func account(_ scope: String) async throws -> String { scope + "." + String(repeating: "b", count: 64) }
    static func save(_ row: DeviceLogin, scope: String, lease: Data) async throws -> KelvinPasskeyProof {
        Effects.log.append("backup")
        if Effects.fault == .backup { throw LoginFailure.unavailable }
        if Effects.fault == .lease { Effects.generation = Data([0]) }
        var verified = row
        if Effects.fault == .proof { verified.key = Data([2]) }
        Effects.log.append("proof")
        return try KelvinPasskeyProof(verified: verified)
    }
    static func delete(_ row: DeviceLogin, scope: String) async throws {
        precondition(row.backupID == row.id); Effects.log.append("rollback")
    }
}

struct AnyView { init(_ value: EmptyView) {} }
struct EmptyView {}
struct ProgressView { init(_ label: String) {} }
class UIHostingController<T> { var rootView: T? }
enum ASExtensionError { enum Code: Int { case failed, userCanceled, credentialIdentityNotFound, matchedExcludedCredential, userInteractionRequired } }
let ASExtensionErrorDomain = "synthetic"
@MainActor class ASCredentialProviderViewController {
    var extensionContext: Self { self }
    var viewIfLoaded: Self? { self }
    var window: Bool? { true }
    func prepareInterface(forPasskeyRegistration request: any ASCredentialRequest) {}
    func prepareInterface(for request: ASSavePasswordRequest) {}
    func performWithoutUserInteractionIfPossible(savePasswordRequest: ASSavePasswordRequest) {}
    func cancelRequest(withError error: NSError) { Effects.log.append("cancel") }
    func completeRegistrationRequest(using value: ASPasskeyRegistrationCredential, completionHandler: Void?) {
        precondition(Effects.archive.entries.first?.credentialID == value.credentialID)
        Effects.log.append("registered")
    }
    func completeSavePasswordRequest(completionHandler: Void?) { Effects.log.append("saved") }
}
'''

CONTROLS = r'''
    func deactivate() { closeVault() }
    func setCovered(_ value: Bool) { covered = value }
    func drain() async { await work?.value }
    var tap: (@MainActor () -> Void)?
    private func show(_ value: ProgressView) {}
    private func problem(_ text: String) { Effects.log.append("problem"); reset() }
    private func confirm(_ id: UUID, host: String, user: String, explanation: String,
                         button: String, progress: String, action: @escaping Operation) {
        Effects.log.append("ask")
        tap = { [weak self] in self?.run(id, label: progress, action) }
    }
'''

DRIVER = r'''
@main struct Checks {
    @MainActor static func main() async {
        let normal = ["ask", "backup", "proof", "write", "index", "registered"]
        let scenarios: [(Effects.Fault, [String], Int)] = [
            (.none, normal, 1), (.index, normal, 1),
            (.backup, ["ask", "backup", "problem"], 0),
            (.proof, ["ask", "backup", "proof", "rollback", "problem"], 0),
            (.lease, ["ask", "backup", "proof", "rollback", "problem"], 0),
            (.write, ["ask", "backup", "proof", "write", "rollback", "problem"], 0),
            (.revokedAfterWrite, ["ask", "backup", "proof", "write", "problem"], 1)
        ]
        for (fault, log, count) in scenarios {
            Effects.reset(fault)
            let view = Provider()
            view.prepareInterface(forPasskeyRegistration: ASPasskeyCredentialRequest())
            await view.drain()
            precondition(Effects.log == ["ask"] && Effects.archive.entries.isEmpty)
            view.tap?(); view.tap?(); await view.drain()
            precondition(Effects.log == log && Effects.archive.entries.count == count)
        }
        let view = Provider()
        Effects.reset()
        view.prepareInterface(forPasskeyRegistration: ASPasskeyCredentialRequest(type: .passkeyAssertion))
        await view.drain()
        precondition(Effects.log == ["cancel"] && Effects.archive.entries.isEmpty)

        Effects.reset()
        view.prepareInterface(forPasskeyRegistration: ASPasskeyCredentialRequest())
        await view.drain()
        let delayedTap = view.tap
        view.deactivate(); view.deactivate()
        delayedTap?(); await view.drain()
        precondition(Effects.log == ["ask", "cancel"] && Effects.archive.entries.isEmpty)

        Effects.reset(); Effects.generation = Data([0])
        view.prepareInterface(forPasskeyRegistration: ASPasskeyCredentialRequest())
        await view.drain()
        precondition(Effects.log == ["problem"])

        Effects.reset()
        var draft = ASSavePasswordRequest(event: .generatedPasswordFilled)
        draft.credential.user = ""
        view.performWithoutUserInteractionIfPossible(savePasswordRequest: draft)
        precondition(Effects.log == ["cancel"])
        Effects.log = []
        view.prepareInterface(for: draft); await view.drain()
        precondition(Effects.log == ["write", "saved"] && Effects.archive.entries.isEmpty)
        var final = ASSavePasswordRequest(event: .formDidDisappear)
        final.credential.user = ""
        Effects.log = []
        view.prepareInterface(for: final); await view.drain()
        precondition(Effects.log == ["write", "index", "saved"] && Effects.archive.entries.count == 1)
        Effects.reset()
        view.prepareInterface(for: final); await view.drain()
        precondition(Effects.log == ["ask"] && Effects.archive.entries.isEmpty)
        let stale = view.tap
        final.credential.user = "demo"
        Effects.log = []
        view.prepareInterface(for: final); stale?(); await view.drain()
        precondition(Effects.log == ["write", "index", "saved"] && Effects.archive.entries.first?.user == "demo")
        let originalRevision = Effects.archive.revision
        Effects.log = []
        view.prepareInterface(for: final); await view.drain()
        precondition(Effects.log == ["saved"] && Effects.archive.revision == originalRevision)

        Effects.log = []
        view.prepareInterface(for: draft); await view.drain()
        precondition(Effects.log == ["write", "saved"])
        Effects.log = []
        view.prepareInterface(for: final); await view.drain()
        precondition(Effects.log == ["write", "saved"] && Effects.archive.entries.count == 1)
        let persisted = Effects.archive.entries[0]
        precondition(!Effects.archive.finishDraft(persisted, ticket: Data(final.sessionID.utf8)))
        Effects.log = []
        view.prepareInterface(for: final); await view.drain()
        precondition(Effects.log == ["saved"])

        final.credential.password = "updated"
        Effects.log = []
        view.prepareInterface(for: final); await view.drain()
        precondition(Effects.log == ["ask"] && Effects.archive.entries.first?.password == "test")
        view.tap?(); await view.drain()
        precondition(Effects.log == ["ask", "write", "index", "saved"] && Effects.archive.entries.first?.password == "updated")
        // A late biometric result may arrive during an interruption. A grant
        // revoked while the cover is up must be rejected before persistence.
        Effects.reset()
        view.setCovered(true)
        view.prepareInterface(for: final)
        while !Effects.loaded && Effects.log.isEmpty { await Task.yield() }
        precondition(Effects.log.isEmpty && Effects.archive.entries.isEmpty)
        Effects.generation = Data([0])
        view.setCovered(false)
        await view.drain()
        precondition(Effects.log == ["problem"] && Effects.archive.entries.isEmpty)

        Effects.reset(.write)
        view.prepareInterface(for: final); await view.drain()
        precondition(Effects.log == ["write", "problem"] && Effects.archive.entries.isEmpty)
    }
}
'''


class ProviderLifecycleTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("swiftc"), "Swift compiler required")
    def test_provider_lifecycle(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "Lifecycle.swift"
            binary = Path(tmp) / "lifecycle"
            source.write_text(portable_source())
            subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "6", "-warnings-as-errors",
                            str(source), "-o", str(binary)], check=True, timeout=120)
            subprocess.run([str(binary)], cwd=tmp, check=True, timeout=30)


if __name__ == "__main__":
    unittest.main()
