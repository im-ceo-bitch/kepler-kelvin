import AuthenticationServices
import CryptoKit
import SwiftUI
import UIKit

// A picker row contains only the metadata shown on screen and the position in
// this immutable, authorized snapshot. Never present aliases for other sites.
private struct ProviderChoice: Identifiable, Sendable {
    let id: UUID
    let index: Int
    let site: String
    let user: String
    let passkey: Bool

    static func matches(in entries: [DeviceLogin], sites: Set<String>, relyingParty: String?,
                        allowedKeys: Set<Data>) throws -> [Self] {
        var rows: [Self] = []
        for (index, item) in entries.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            let site: String
            if let keyID = item.credentialID {
                guard let relyingParty, item.hosts == [relyingParty], item.deviceBound != true,
                      allowedKeys.isEmpty || allowedKeys.contains(keyID) else { continue }
                site = relyingParty
            } else {
                guard item.password != nil, let host = item.hosts.first(where: sites.contains) else { continue }
                site = host
            }
            guard item.isValid else { continue }
            rows.append(Self(id: item.id, index: index, site: site, user: item.user, passkey: item.credentialID != nil))
        }
        try Task.checkCancellation()
        return rows
    }

    static func index(of record: UUID, in entries: [DeviceLogin]) throws -> Int {
        for (index, item) in entries.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            if item.id == record, item.isValid { return index }
        }
        throw LoginFailure.notFound
    }
}

// Keep technical identifiers in reading order inside RTL sentences. Credential
// data is never interpreted as a localized string key or a format string.
private func siteText(_ site: String) -> String { "\u{2066}" + site + "\u{2069}" }
private func accountText(_ user: String) -> String { "\u{2068}" + user + "\u{2069}" }

// One ticket per invocation and one ticket per visible choice. An old view,
// delayed biometric callback or double tap must never complete a later request.
@MainActor final class Provider: ASCredentialProviderViewController {
    private enum BackupIssue: Error { case notVerified }
    private struct Access {
        let lease: Data
        let scope: String
        let key: SymmetricKey
        let archive: LoginArchive
    }
    private typealias Operation = @MainActor (Provider, UUID) async throws -> Void
    private typealias Authorized = @MainActor (Provider, UUID, Access) async throws -> Void
    private var startWhenVisible: (() -> Void)?
    private var child: UIHostingController<AnyView>?
    // Lazy SwiftUI row closures must not retain the decrypted snapshot.
    private var pickerAccess: Access?
    private var ticket: UUID?
    private var work: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var covered = false
    private func t(_ key: String) -> String {
        Bundle.main.localizedString(forKey: key, value: nil, table: "Provider")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        for event in [UIScene.didEnterBackgroundNotification, UIApplication.didEnterBackgroundNotification,
                      UIApplication.protectedDataWillBecomeUnavailableNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(closeVault), name: event, object: nil)
        }
        for event in [UIScene.willDeactivateNotification, UIApplication.willResignActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(cover), name: event, object: nil)
        }
        for event in [UIScene.didActivateNotification, UIApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(uncover), name: event, object: nil)
        }
    }
    // Temporary inactivity includes the biometric sheet. Cover sensitive UI
    // without cancelling authentication. A background transition cancels it.
    @objc private func cover() {
        covered = true
        child?.view.isHidden = true
        child?.view.accessibilityElementsHidden = true
    }
    @objc private func uncover() {
        covered = false
        child?.view.isHidden = false
        child?.view.accessibilityElementsHidden = false
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        let action = startWhenVisible
        startWhenVisible = nil
        action?()
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || isMovingFromParent { closeVault() }
    }
    private func show<V: View>(_ content: V, failure: Bool = false) {
        guard let visible = ticket else { return }
        let title = failure ? t("close") : t("cancel")
        let dismiss: () -> Void = { [weak self] in
            guard let self, self.ticket == visible else { return }
            if failure { self.cancel(.failed) } else { self.closeVault() }
        }
        let screen = AnyView(NavigationStack {
            content.navigationTitle("Kelvin Vault").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(title, action: dismiss)
                            .accessibilityIdentifier("kelvin.provider.dismiss")
                    }
                }
                .accessibilityAction(.escape) { dismiss() }
        }.id(visible).privacySensitive())
        if let child { child.rootView = screen; return }
        let host = UIHostingController(rootView: screen)
        child = host
        addChild(host)
        host.view.isHidden = covered
        host.view.accessibilityElementsHidden = covered
        host.view.accessibilityViewIsModal = true
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }
    private func reset() {
        timer?.cancel()
        timer = nil
        work?.cancel()
        work = nil
        ticket = nil
        pickerAccess = nil
        startWhenVisible = nil
        child?.rootView = AnyView(EmptyView())
    }
    @objc private func closeVault() {
        if ticket != nil { cancel(.userCanceled) }
    }
    private func cancel(_ code: ASExtensionError.Code) {
        reset()
        extensionContext.cancelRequest(withError: NSError(domain: ASExtensionErrorDomain, code: code.rawValue))
    }
    private func ensure(_ id: UUID) throws {
        try Task.checkCancellation()
        guard ticket == id else { throw CancellationError() }
    }
    private func ready(_ id: UUID, _ access: Access, snapshot: LoginArchive? = nil) async throws {
        // Face ID can finish before the extension is active again. Never issue
        // a credential while covered. Repeat disk and grant checks after waiting.
        repeat {
            try ensure(id)
            while covered {
                try await Task.sleep(for: .milliseconds(60))
                try ensure(id)
            }
            try await DeviceLogins.current(snapshot ?? access.archive, scope: access.scope, lease: access.lease)
            try ensure(id)
        } while covered
        guard try DeviceLogins.active() == access.lease else { throw LoginFailure.changed }
    }
    private func run(_ id: UUID, label: String? = nil, _ action: @escaping Operation) {
        guard ticket == id else { return }
        let next = UUID()
        ticket = next
        show(ProgressView(label ?? t("unlocking")))
        work = Task { @MainActor [weak self] in
            guard let self else { return }
            do { try ensure(next); try await action(self, next) }
            catch {
                guard ticket == next else { return }
                switch error {
                case LoginFailure.cancelled, is CancellationError: cancel(.userCanceled)
                case LoginFailure.notFound: cancel(.credentialIdentityNotFound)
                case KelvinPasskeyError.excluded: cancel(.matchedExcludedCredential)
                case KelvinPasskeyError.existingAccount:
                    problem(t("existing"))
                case LoginFailure.changed:
                    problem(t("changed"))
                case BackupIssue.notVerified:
                    problem(t("backupError"))
                default:
                    problem(t("unlockHelp"))
                }
            }
        }
    }
    private func problem(_ text: String) {
        ticket = UUID()
        let title = t("failure")
        show(ContentUnavailableView {
            Label(title, systemImage: "exclamationmark.circle")
        } description: {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        }.accessibilityIdentifier("kelvin.provider.error"), failure: true)
    }
    private func start(label: String? = nil, _ action: @escaping Authorized) {
        reset()
        let id = UUID()
        ticket = id
        // Bound the lifetime even if iOS never presents the prepared controller.
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.closeVault()
        }
        let begin = { [weak self] () -> Void in
            guard let self, self.ticket == id else { return }
            self.run(id, label: label) { controller, current in
                let lease = try await DeviceLogins.offMain { try DeviceLogins.active() }
                try controller.ensure(current)
                let owner = try DeviceLogins.owner(lease)
                let key = try await DeviceLogins.unlock(owner, create: false)
                try controller.ensure(current)
                let archive = try await DeviceLogins.load(owner, key: key, lease: lease)
                let access = Access(lease: lease, scope: owner, key: key, archive: archive)
                try await controller.ready(current, access)
                try await action(controller, current, access)
            }
        }
        if viewIfLoaded?.window != nil { begin() } else { startWhenVisible = begin }
    }
    private func confirm(_ id: UUID, host: String, user: String, explanation: String,
                         button: String, progress: String, action: @escaping Operation) {
        show(List {
            Section {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: siteText(host)).font(.headline)
                    if !user.isEmpty { Text(verbatim: accountText(user)).foregroundStyle(.secondary) }
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            } footer: {
                Text(verbatim: explanation).font(.callout).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("kelvin.provider.disclosure")
            }
            Section {
                Button { [weak self] in
                    guard let self, !self.covered else { return }
                    self.run(id, label: progress, action)
                } label: {
                    Text(verbatim: button).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("kelvin.provider.confirm")
            }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
        })
    }

    // The shared vault key is protected by .userPresence. Never try to bypass
    // authentication even when the caller asks for a silent path.
    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        cancel(.userInteractionRequired)
    }
    override func provideCredentialWithoutUserInteraction(for credentialIdentity: ASPasswordCredentialIdentity) {
        cancel(.userInteractionRequired)
    }
    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {
        if credentialRequest.type == .passkeyAssertion,
           let request = credentialRequest as? ASPasskeyCredentialRequest,
           request.clientDataHash.count == 32,
           let identity = request.credentialIdentity as? ASPasskeyCredentialIdentity {
            select(identity.recordIdentifier, hash: request.clientDataHash) { $0.matches(identity) }
        } else if credentialRequest.type == .password,
                  let identity = credentialRequest.credentialIdentity as? ASPasswordCredentialIdentity {
            select(identity.recordIdentifier) { $0.matches(identity) }
        } else { cancel(.credentialIdentityNotFound) }
    }
    override func prepareInterfaceToProvideCredential(for credentialIdentity: ASPasswordCredentialIdentity) {
        select(credentialIdentity.recordIdentifier) { $0.matches(credentialIdentity) }
    }
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        presentLogins(sites: Set(serviceIdentifiers.compactMap(DeviceLogin.service)))
    }
    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier],
                                        requestParameters: ASPasskeyCredentialRequestParameters) {
        presentLogins(sites: Set(serviceIdentifiers.compactMap(DeviceLogin.service)),
                      hash: requestParameters.clientDataHash,
                      relyingParty: requestParameters.relyingPartyIdentifier,
                      allowedKeys: Set(requestParameters.allowedCredentials))
    }
    private func select(_ record: String?, hash: Data? = nil, matches: @escaping (DeviceLogin) -> Bool) {
        guard let record, let wanted = UUID(uuidString: record) else { cancel(.credentialIdentityNotFound); return }
        start { controller, id, access in
            let entries = access.archive.entries
            let index = try await DeviceLogins.offMain { try ProviderChoice.index(of: wanted, in: entries) }
            try controller.ensure(id)
            let row = entries[index]
            // Verify the exact username/domain or RP ID/handle/credential ID again.
            guard matches(row) else { throw LoginFailure.notFound }
            try await controller.fill(row, hash: hash, access: access, id: id)
        }
    }
    private func presentLogins(sites: Set<String>, hash: Data? = nil,
                               relyingParty: String? = nil, allowedKeys: Set<Data> = []) {
        start { controller, id, access in
            let entries = access.archive.entries
            let rows = try await DeviceLogins.offMain {
                try ProviderChoice.matches(in: entries, sites: sites, relyingParty: relyingParty, allowedKeys: allowedKeys)
            }
            try await controller.ready(id, access)
            let prompt = controller.t("empty")
            let progress = controller.t("signingIn")
            let key = controller.t("passkey")
            let password = controller.t("password")
            controller.pickerAccess = access
            controller.show(List {
                if rows.isEmpty { Text(verbatim: prompt).fixedSize(horizontal: false, vertical: true) }
                ForEach(rows) { [weak controller] choice in
                    Button {
                        guard let controller, !controller.covered else { return }
                        controller.run(id, label: progress) { view, next in
                            guard let selected = view.pickerAccess else { throw LoginFailure.changed }
                            view.pickerAccess = nil
                            let row = selected.archive.entries[choice.index]
                            guard row.id == choice.id else { throw LoginFailure.changed }
                            try await view.fill(row, hash: hash, access: selected, id: next)
                        }
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                if !choice.user.isEmpty { Text(verbatim: accountText(choice.user)) }
                                Text(verbatim: siteText(choice.site)).font(.callout).foregroundStyle(.secondary)
                            }.fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: choice.passkey ? "person.badge.key" : "key")
                                .accessibilityHidden(true)
                        }.frame(minHeight: 44)
                    }
                    .accessibilityValue(Text(verbatim: choice.passkey ? key : password))
                    .accessibilityIdentifier("kelvin.provider.choice")
                }
            })
        }
    }
    private func fill(_ row: DeviceLogin, hash: Data?, access: Access, id: UUID) async throws {
        try await ready(id, access)
        if let password = row.password {
            let credential = ASPasswordCredential(user: row.user, password: password)
            reset()
            extensionContext.completeRequest(withSelectedCredential: credential, completionHandler: nil)
            return
        }
        guard let hash, hash.count == 32, let rp = row.hosts.first, row.deviceBound != true else { throw LoginFailure.denied }
        if row.backupID != nil {
            guard access.lease.last == 1 else { throw LoginFailure.denied }
            let proof: KelvinPasskeyProof
            do { proof = try await KelvinPasskeyBackup.verify(row, scope: access.scope) }
            catch { throw BackupIssue.notVerified }
            try await assertKey(row, hash, proof, access, id)
        } else {
            // Credential Exchange gives us no API to query the source provider.
            confirm(id, host: rp, user: row.user,
                explanation: t("imported"),
                button: t("copyReady"),
                progress: t("signingIn")) { view, next in
                    try await view.assertKey(row, hash, KelvinPasskeyProof(verified: row), access, next)
                }
        }
    }
    private func assertKey(_ row: DeviceLogin, _ hash: Data, _ proof: KelvinPasskeyProof,
                           _ access: Access, _ id: UUID) async throws {
        let credential = try row.assertion(hash: hash, proof: proof)
        try await ready(id, access)
        reset()
        extensionContext.completeAssertionRequest(using: credential, completionHandler: nil)
    }

    private func indexed(_ snapshot: LoginArchive, access: Access, id: UUID) async throws {
        try await ready(id, access, snapshot: snapshot)
        // The archive is durable even if the keyboard index is unavailable.
        // Opening Passwords in the host always retries a full replacement.
        try? await DeviceLogins.refreshIndex(snapshot, scope: access.scope, lease: access.lease)
        try await ready(id, access, snapshot: snapshot)
    }

    override func prepareInterface(forPasskeyRegistration registrationRequest: any ASCredentialRequest) {
        guard registrationRequest.type == .passkeyRegistration,
              let request = registrationRequest as? ASPasskeyCredentialRequest,
              let registration = try? KelvinPasskeyRegistration(request: request) else { cancel(.failed); return }
        start { view, id, access in
            guard access.lease.last == 1 else {
                view.problem(view.t("signInFirst"))
                return
            }
            try registration.check(in: access.archive)
            view.confirm(id, host: registration.rp, user: registration.user,
                explanation: view.t("consent"),
                button: view.t("create"),
                progress: view.t("verifying")) { controller, token in
                    try await controller.register(registration, access: access, id: token)
                }
        }
    }
    private func register(_ registration: KelvinPasskeyRegistration, access: Access, id: UUID) async throws {
        try await ready(id, access)
        var row = try registration.make(in: access.archive)
        row.backupID = row.id
        do { row.backupOwner = try await KelvinPasskeyBackup.account(access.scope) }
        catch { throw BackupIssue.notVerified }
        try await ready(id, access)
        var next = access.archive
        guard next.insert(row) else { throw LoginFailure.changed }
        let proof: KelvinPasskeyProof
        do { proof = try await KelvinPasskeyBackup.save(row, scope: access.scope, lease: access.lease) }
        catch { throw BackupIssue.notVerified }
        let credential: ASPasskeyRegistrationCredential
        let written: LoginArchive
        do {
            try await ready(id, access)
            credential = try registration.finish(row, proof: proof)
            written = try await DeviceLogins.commit(next, scope: access.scope, key: access.key, lease: access.lease)
        } catch {
            let scope = access.scope
            let rollback = row
            _ = await Task.detached { try? await KelvinPasskeyBackup.delete(rollback, scope: scope) }.value
            throw error
        }
        // Once durably saved, never discard a key on a late system cancellation.
        try await indexed(written, access: access, id: id)
        reset()
        extensionContext.completeRegistrationRequest(using: credential, completionHandler: nil)
    }

    @available(iOS 26.2, *)
    override func performWithoutUserInteractionIfPossible(savePasswordRequest: ASSavePasswordRequest) {
        cancel(.userInteractionRequired)
    }

    @available(iOS 26.2, *)
    override func prepareInterface(for savePasswordRequest: ASSavePasswordRequest) {
        guard let host = DeviceLogin.service(savePasswordRequest.serviceIdentifier),
              !savePasswordRequest.sessionID.isEmpty else { cancel(.failed); return }
        let credential = savePasswordRequest.credential
        let incoming = DeviceLogin(user: credential.user, hosts: [host], title: host, password: credential.password)
        guard incoming.isValid else { cancel(.failed); return }
        let session = Data(SHA256.hash(data: Data(savePasswordRequest.sessionID.utf8)))
        let draft: Bool
        let explicit: Bool
        switch savePasswordRequest.event {
        case .generatedPasswordFilled: draft = true; explicit = false
        case .userInitiated: draft = false; explicit = true
        case .formDidDisappear: draft = false; explicit = false
        @unknown default: cancel(.failed); return
        }
        start(label: t("saveLocal") + " · " + siteText(host)) { view, id, access in
            var next = access.archive
            if draft {
                try next.stage(incoming, ticket: session)
                try await view.save(next, access: access, id: id, index: false)
                return
            }
            let matched = next.finishDraft(incoming, ticket: session)
            let plan = try PasswordChange.plan(incoming, in: next)
            let progress = view.t("saving")
            let update: Bool
            switch plan {
            case .ambiguous:
                view.problem(view.t("conflict"))
                return
            case .unchanged:
                // Idempotent Safari retries must not rewrite every secret, churn
                // the revision, or invalidate a simultaneous edit in Kelvin.
                if next.needsDraftCleanup {
                    try await view.save(next, access: access, id: id, index: false)
                } else {
                    try await view.ready(id, access)
                    view.finishPasswordSave()
                }
                return
            case .insert: update = false
            case .update: update = true
            }
            try plan.apply(incoming, to: &next)
            // On a new, identified login, the OS save request and device-owner
            // challenge suffice. A disappearing form does not prove site acceptance.
            if !update && (explicit || matched || !incoming.user.isEmpty) {
                try await view.save(next, access: access, id: id, index: true)
            } else {
                let confirmed = next
                view.confirm(id, host: host, user: incoming.user,
                    explanation: update
                        ? view.t("updatePrompt")
                        : view.t("withoutUser"),
                    button: update ? view.t("update") : view.t("save"),
                    progress: progress) { controller, token in
                        try await controller.save(confirmed, access: access, id: token, index: true)
                    }
            }
        }
    }

    @available(iOS 26.2, *)
    private func save(_ next: LoginArchive, access: Access, id: UUID, index: Bool) async throws {
        try await ready(id, access)
        let written = try await DeviceLogins.commit(next, scope: access.scope, key: access.key, lease: access.lease)
        if index { try await indexed(written, access: access, id: id) }
        else { try await ready(id, access, snapshot: written) }
        finishPasswordSave()
    }

    @available(iOS 26.2, *)
    private func finishPasswordSave() {
        reset()
        extensionContext.completeSavePasswordRequest(completionHandler: nil)
    }
}
