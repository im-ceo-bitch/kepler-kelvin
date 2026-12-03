import SwiftUI
import UniformTypeIdentifiers

/// Explicit, manual replicated snapshot workflow. No background secret access.
public struct PersonalStorageView: View {
    public typealias Exporter = @MainActor () async throws -> Data
    public typealias Importer = @MainActor (Data) async throws -> Void
    public typealias ReplacementValidator = @MainActor (Data, Data) throws -> Void
    public typealias VaultExporter = @MainActor () async throws -> [PersonalVaultEntry]
    private let role: PersonalRole
    private let domain: PersonalStorageDomain
    private let exporter: Exporter?
    private let importer: Importer?
    private let vaultExporter: VaultExporter?
    private let validateReplacement: ReplacementValidator?
    @Environment(\.scenePhase) private var phase
    @State private var nodes = ["", "", ""]
    @State private var phrase = ""
    @State private var root: PersonalStorageRoot?
    @State private var client: PersonalStorageClient?
    @State private var digest: Data?
    @State private var loaded = false
    @State private var entries: [PersonalVaultEntry] = []
    @State private var title = ""
    @State private var login = ""
    @State private var secret = ""
    @State private var notice = ""
    @State private var testOnly = false
    @State private var busy = false
    @State private var work: Task<Void, Never>?
    @State private var confirmImport = false
    @State private var confirmPublish = false
    @State private var confirmRepair = false
    @State private var confirmLocalCopy = false
    @State private var pending: Data?
    @State private var previousMemory: Data?
    @State private var documentPicker = false
    @State private var reveal: UUID?
    @State private var recoveryDetails = ""
    public init(role: PersonalRole, domain: PersonalStorageDomain, exporter: Exporter? = nil, importer: Importer? = nil, vaultExporter: VaultExporter? = nil, validateReplacement: ReplacementValidator? = nil) {
        self.role = role; self.domain = domain; self.exporter = exporter; self.importer = importer; self.vaultExporter = vaultExporter; self.validateReplacement = validateReplacement
    }
    public var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 16) {
            Text(domain == .vault ? "Shared Vault · test" : "Kelvin Memory · test").font(.title2.bold())
            Text("Manual encrypted snapshots on three independent HTTPS replicas. No blockchain finality or production storage guarantee. Do not use real secrets or funds.").font(.footnote)
            if root == nil {
                Toggle("Test-only identity and data", isOn: $testOnly)
                ForEach(0..<3, id: \.self) { index in TextField("HTTPS replica \(index+1)", text: $nodes[index]).textFieldStyle(.roundedBorder).autocorrectionDisabled() }
                SecureField("24 recovery words", text: $phrase).textFieldStyle(.roundedBorder).privacySensitive()
                Button("Unlock storage") { connect() }.disabled(!testOnly || phrase.isEmpty || busy)
            } else {
                Button("Lock storage") { lock() }
                Button(recoveryDetails.isEmpty ? "Show local recovery checkpoint" : "Hide local recovery checkpoint") {
                    if !recoveryDetails.isEmpty { recoveryDetails = ""; return }
                    do {
                        guard let root, let checkpoint = try PersonalStorageCheckpointStore.confirmed(locator: root.locator) else { notice = "No local checkpoint yet."; return }
                        let hash = checkpoint.digest.map { String(format: "%02x", $0) }.joined()
                        recoveryDetails = "Version \(checkpoint.sequence)\nLocator: \(root.locator)\nSHA-256: \(hash)"
                    } catch { notice = error.localizedDescription }
                }
                if !recoveryDetails.isEmpty {
                    Text("Private metadata for offline replica recovery. It is a local record, not blockchain finality.").font(.caption)
                    Text(recoveryDetails).font(.caption.monospaced()).textSelection(.enabled).privacySensitive()
                }
                Button("Read replicas for editing") { run { client, root in
                    let result = try await client.readForEdit(root: root)
                    try Task.checkCancellation()
                    if domain == .vault { entries = try result.0.map(PersonalVaultEntry.decode) ?? [] } else { previousMemory = result.0 }
                    digest = result.1; loaded = true; notice = result.0 == nil ? "No remote snapshot. You may initialize one." : "Replicas agree. Changes remain local until published."
                }}
                if domain == .vault {
                    Button("Restore read-only from replicas") { run { client, root in
                        let data = try await client.restore(root: root); try Task.checkCancellation()
                        entries = try PersonalVaultEntry.decode(data); loaded = false; notice = "Read-only recovery. Read all replicas before editing."
                    }}
                    ForEach(entries) { item in
                        VStack(alignment: .leading) { Text(item.title).font(.headline); Text(item.login).font(.caption); if let website = item.website, !website.isEmpty { Text(website).font(.caption) }
                            if reveal == item.id { Text(item.secret).privacySensitive(); if let note = item.note, !note.isEmpty { Text(note).privacySensitive() }; if let file = item.document { Text("Document: \(file.count) bytes").font(.caption) }; Button("Hide") { reveal = nil } }
                            else { Button("Reveal") { reveal = item.id } }
                            if loaded { Button("Remove locally", role: .destructive) { entries.removeAll { $0.id == item.id }; reveal = nil } }
                        }.padding(.vertical, 4)
                    }
                    if loaded {
                        if vaultExporter != nil { Button("Copy eligible local Vault entries") { confirmLocalCopy = true } }
                        TextField("Name", text: $title).textFieldStyle(.roundedBorder)
                        TextField("Username / site (optional)", text: $login).textFieldStyle(.roundedBorder)
                        SecureField("Password or note", text: $secret).textFieldStyle(.roundedBorder)
                        Button("Add locally") { do { let entry = try PersonalVaultEntry(title: title, login: login, secret: secret); let next = entries + [entry]; _ = try PersonalVaultEntry.encode(next); entries = next; title = ""; login = ""; secret = "" } catch { notice = error.localizedDescription } }
                        Button("Add PDF locally") { documentPicker = true }.disabled(title.isEmpty)
                        Button("Publish encrypted Vault snapshot") { confirmPublish = true }
                    }
                } else {
                    if loaded, exporter != nil { Button("Publish workspace memory archive") { confirmPublish = true } }
                    if importer != nil { Button("Download memory for import") { run { client, root in
                        let data = try await client.restore(root: root); try Task.checkCancellation(); pending = data; confirmImport = true
                    }} }
                }
                Button("Repair interrupted publication") { confirmRepair = true }
            }
            if busy { ProgressView() }
            Text(notice).font(.footnote)
        }.padding(20).frame(maxWidth: 600).frame(maxWidth: .infinity) }
        .disabled(busy).privacySensitive()
        .overlay { if phase != .active { Rectangle().fill(.background).ignoresSafeArea() } }
        .onChange(of: phase) { _, value in if value == .background { lock() } }
        .onDisappear { lock() }
        .fileImporter(isPresented: $documentPicker, allowedContentTypes: [.pdf]) { result in
            do { let url = try result.get(); let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }; guard loaded, (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max) <= 3_000_000 else { throw PersonalStorageError.tooLarge }; let bytes = try Data(contentsOf: url); let entry = try PersonalVaultEntry(title: title, login: login, secret: "", document: bytes); let next = entries + [entry]; _ = try PersonalVaultEntry.encode(next); entries = next; title = ""; login = ""; secret = "" } catch { notice = error.localizedDescription }
        }
        .confirmationDialog("Copy eligible local records?", isPresented: $confirmLocalCopy) {
            Button("Copy without deleting originals") { run { _, _ in
                guard loaded, let vaultExporter else { throw PersonalStorageError.invalid }
                let imported = try await vaultExporter(); try Task.checkCancellation(); var next = entries
                for item in imported { if let old = next.first(where: { $0.id == item.id }) { guard old == item else { throw PersonalStorageError.conflict } } else { next.append(item) } }
                _ = try PersonalVaultEntry.encode(next); entries = next; notice = "Eligible local records copied. Review before publishing. Originals unchanged."
            }}
        } message: { Text("Copies passwords, notes and supported PDFs only. No passkeys, provider tokens or financial keys. Conflicts are not overwritten.") }
        .confirmationDialog("Publish the current snapshot?", isPresented: $confirmPublish, titleVisibility: .visible) {
            Button("Publish to three replicas") { run { client, root in
                let data: Data
                if domain == .vault { data = try PersonalVaultEntry.encode(entries) } else if let exporter {
                    data = try await exporter()
                    if digest != nil { guard let previousMemory, let validateReplacement else { throw PersonalStorageError.invalid }; try validateReplacement(previousMemory, data) }
                } else { throw PersonalStorageError.invalid }
                try Task.checkCancellation(); try await client.publish(data, root: root, expectedDigest: digest); try Task.checkCancellation(); loaded = false; digest = nil; previousMemory = nil; notice = "All three replicas confirmed. Read again before editing."
            }}
        } message: { Text("This replaces the current encrypted snapshot. An interrupted publication may need repair. Existing local Vault and memory are not deleted.") }
        .confirmationDialog("Repair the latest signed snapshot?", isPresented: $confirmRepair) { Button("Repair") { run { client, root in try await client.repair(root: root); try Task.checkCancellation(); loaded = false; digest = nil; notice = "Replicas confirmed. Read again." } } }
        .confirmationDialog("Import downloaded memory archive?", isPresented: $confirmImport) { Button("Import without overwrite") { run { _, _ in guard let data = pending, let importer else { throw PersonalStorageError.invalid }; pending = nil; try await importer(data); try Task.checkCancellation(); notice = "Memory archive imported without overwriting existing workspaces." } }; Button("Cancel", role: .cancel) { pending = nil } }
    }
    private func connect() {
        let input = phrase; phrase = ""; let endpoints = nodes; busy = true
        work = Task { @MainActor in
            defer { if !Task.isCancelled { busy = false } }
            do { let cert = try await Task.detached { try PersonalIdentityStore.unlock(role: role) }.value
                try Task.checkCancellation(); guard let cert else { throw PersonalStorageError.invalid }
                let value = try PersonalStorageRoot(phrase: input, expectedIdentity: cert.identityID, domain: domain)
                let transport = try PersonalStorageClient(origins: endpoints); root = value; client = transport; notice = "Root-only test session unlocked."
            } catch { if !Task.isCancelled { notice = error.localizedDescription } }
        }
    }
    private func run(_ operation: @escaping @MainActor (PersonalStorageClient, PersonalStorageRoot) async throws -> Void) {
        guard let client, let root, !busy else { return }; busy = true; notice = ""; recoveryDetails = ""
        work = Task { @MainActor in defer { if !Task.isCancelled { busy = false } }; do { try await operation(client, root) } catch { if !Task.isCancelled { loaded = false; digest = nil; notice = error.localizedDescription } } }
    }
    private func lock() { recoveryDetails = ""; work?.cancel(); work = nil; client?.close(); client = nil; root = nil; digest = nil; loaded = false; entries = []; pending = nil; previousMemory = nil; phrase = ""; title = ""; login = ""; secret = ""; reveal = nil; busy = false; testOnly = false; notice = ""; confirmImport = false; confirmPublish = false; confirmRepair = false; confirmLocalCopy = false }
}

public struct PersonalVaultEntry: Codable, Identifiable, Equatable {
    public let id: UUID, title: String, login: String, secret: String, document: Data?
    public let website: String?, note: String?
    public init(id: UUID = UUID(), title: String, login: String, secret: String, document: Data? = nil, website: String? = nil, note: String? = nil) throws {
        self.id = id; self.title = title; self.login = login; self.secret = secret; self.document = document; self.website = website; self.note = note; try validate()
    }
    private func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 256, login.utf8.count <= 1024, secret.utf8.count <= 8192, (website?.utf8.count ?? 0) <= 2048, (note?.utf8.count ?? 0) <= 8192,
              document.map({ $0.count <= 3_000_000 && $0.starts(with: Data("%PDF-".utf8)) && secret.isEmpty }) ?? !secret.isEmpty else { throw PersonalStorageError.invalid }
    }
    private struct Payload: Codable { let version: Int; let entries: [PersonalVaultEntry] }
    public static func encode(_ entries: [Self]) throws -> Data {
        guard entries.count <= 500, Set(entries.map(\.id)).count == entries.count else { throw PersonalStorageError.invalid }; for item in entries { try item.validate() }
        let bytes = try JSONEncoder().encode(Payload(version: 1, entries: entries)); guard bytes.count <= PersonalStorageRoot.maximumPlaintext else { throw PersonalStorageError.tooLarge }; return bytes
    }
    public static func decode(_ bytes: Data) throws -> [Self] {
        guard bytes.count <= PersonalStorageRoot.maximumPlaintext else { throw PersonalStorageError.tooLarge }; let payload = try JSONDecoder().decode(Payload.self, from: bytes); guard payload.version == 1 else { throw PersonalStorageError.invalid }; _ = try encode(payload.entries); return payload.entries
    }
}
