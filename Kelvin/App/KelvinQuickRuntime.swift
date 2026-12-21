import Foundation
import SwiftUI
import UIKit
import Security
import ActivityKit
import KelvinPassKit

// Single app-process composition root. Widget extension never links Vault or provider code.
@MainActor final class KelvinQuickRuntime {
    static let shared = KelvinQuickRuntime()
    private weak var current: AppState?
    private var running = false
    private var result: (token: String, session: KelvinSession, workspace: UUID, date: Date, text: String, saved: Bool)?
    private var expiration: Task<Void, Never>?
    private init() {}

    func state(for session: KelvinSession) -> AppState {
        if let current, current.session == session, !current.sessionExpired, !current.retired { return current }
        current?.retireOperations()
        if result?.session != session { invalidate() }
        let state = AppState(session: session)
        current = state
        return state
    }
    func retireSession(_ session: KelvinSession) {
        if current?.session == session { current?.retireOperations(); current = nil }
        if result?.session == session { invalidate() }
    }
    func invalidate() { expiration?.cancel(); expiration = nil; result = nil }
    private func retainResult(_ text: String, saved: Bool, state: AppState, workspace: UUID) -> String {
        invalidate()
        let token = UUID().uuidString
        result = (token, state.session, workspace, Date(), text, saved)
        expiration = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            if self?.result?.token == token { self?.invalidate() }
        }
        return token
    }
    private func session() throws -> KelvinSession {
        try Task.checkCancellation()
        guard UIApplication.shared.isProtectedDataAvailable,
              UserDefaults.standard.string(forKey: KelvinSessionStore.pendingDeletionKey) == nil,
              UserDefaults.standard.string(forKey: KelvinSessionStore.pendingSignoutKey) == nil,
              let session = KelvinSessionStore.read() else { throw KelvinError.denied }
        return session
    }
    struct Confirmation {
        fileprivate let session: KelvinSession
        fileprivate let workspace: UUID?
        fileprivate let date: Date
    }
    func confirmationIdentity() throws -> Confirmation {
        let identity = try session()
        let selected = current.flatMap { $0.session == identity ? $0.workspace : nil }
            ?? UserDefaults.standard.string(forKey: "kelvin.quick.workspace." + identity.account.id).flatMap(UUID.init(uuidString:))
        return .init(session: identity, workspace: selected, date: Date())
    }
    func checkConfirmationIdentity(_ expected: Confirmation) throws {
        guard try session() == expected.session, Date().timeIntervalSince(expected.date) < 120 else { throw KelvinError.denied }
        if let selected = current?.workspace, let expectedWorkspace = expected.workspace, selected != expectedWorkspace { throw KelvinError.wrongWorkspace }
    }
    static func rememberWorkspace(_ state: AppState) {
        guard let w = state.workspace, KelvinSessionStore.read() == state.session else { return }
        UserDefaults.standard.set(w.uuidString, forKey: "kelvin.quick.workspace." + state.session.account.id)
    }
    private func preparedState() async throws -> AppState {
        let session = try session()
        let state = state(for: session)
        guard !state.busy, !state.sessionExpired else { throw KelvinError.busy }
        try await state.prepareSystemQuickState()
        guard try self.session() == state.session, state.workspace != nil, !state.busy else { throw KelvinError.denied }
        return state
    }
    // Only call after an authenticated system intent and its explicit confirmation.
    private func execute<T>(_ confirmation: Confirmation, _ work: (AppState, KelvinQuickPermit) async throws -> T) async throws -> T {
        guard !running else { throw KelvinError.busy }; running = true
        defer { running = false }
        try checkConfirmationIdentity(confirmation)
        let state = try await preparedState()
        try checkConfirmationIdentity(confirmation)
        guard let w = state.workspace else { throw KelvinError.wrongWorkspace }
        let epoch = state.vaultAuthorizationEpoch
        // The system authenticates the App Intent. Respect the separate Vault Face ID
        // preference too; if the OS cannot present LA in the background, fail closed.
        if state.vaultFaceIDEnabled {
            try await AppleVault.authorizeManagement(reason: KelvinLanguage.text("Authorize Kelvin Vault management"), cancelTitle: KelvinLanguage.text("Cancel"))
        }
        guard try session() == state.session, state.workspace == w, state.vaultAuthorizationEpoch == epoch, !state.busy else { throw KelvinError.denied }
        let permit = KelvinQuickPermit(state: state, workspace: w, epoch: epoch)
        defer { permit.invalidate() }
        try permit.check(state)
        return try await work(state, permit)
    }
    func chat(_ input: String, confirmation: Confirmation) async throws -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 2500,
              PassLocalDialogue.credential(text) == nil, PassLocalDialogue.titledNote(text) == nil,
              KelvinPrivateDocumentIntent.route(text) == nil, PassLocalDialogue.followUp(text) == nil,
              LocalVaultIntelligence.route(text) == .chat else { throw KelvinQuickError.protectedInput }
        return try await execute(confirmation) { state, permit in
            guard !state.passOfflineMode, !state.passChatAtLimit, let w = state.workspace else { throw KelvinError.denied }
            let account = PassSIWCAccount.shared
            await account.restoreConnection()
            try permit.check(state)
            guard let model = account.status().confirmedModel else { throw KelvinQuickError.connection }
            let response = try await state.vaultChatReply(text, model: model, workspace: w, requestID: UUID(), quickPermit: permit)
            try permit.check(state)
            return retainResult(response, saved: false, state: state, workspace: w)
        }
    }
    func answer(_ token: String, saved: Bool) -> String? {
        guard let result, result.token == token, result.saved == saved, Date().timeIntervalSince(result.date) < 120,
              (try? session()) == result.session else { return nil }
        if let current, current.workspace != result.workspace { return nil }
        return result.text
    }
    func generatePassword(title: String, confirmation: Confirmation) async throws -> String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 120, !name.contains("\n"),
              PassLocalDialogue.credential(name) == nil else { throw KelvinQuickError.protectedInput }
        return try await execute(confirmation) { state, permit in
            guard let w = state.workspace else { throw KelvinError.wrongWorkspace }
            // Cryptographically random, local-only, never an intent parameter or result.
            var random = [UInt8](repeating: 0, count: 24)
            guard random.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }) == errSecSuccess else { throw KelvinError.denied }
            let password = Data(random).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") + "aA1!"
            var metadata = VaultCardMetadata(); metadata.title = name; metadata.kind = VaultItem.Kind.password.rawValue
            _ = try await state.saveVaultCard(workspace: w, metadata: metadata, fields: [.init(label: "Password", value: password)], description: "", privateChat: true, quickPermit: permit)
            return retainResult("saved", saved: true, state: state, workspace: w)
        }
    }
}

// Unforgeable outside this file, short-lived and bound to the exact live state.
// Does not set vaultAuthorized, unlock the foreground UI, or change default guards.
@MainActor final class KelvinQuickPermit {
    private weak var owner: AppState?
    private let workspace: UUID, epoch: UUID, issued = Date()
    private var valid = true
    fileprivate init(state: AppState, workspace: UUID, epoch: UUID) { owner = state; self.workspace = workspace; self.epoch = epoch }
    fileprivate func invalidate() { valid = false }
    func check(_ state: AppState) throws {
        try state.requireVaultSession()
        guard valid, owner === state, state.workspace == workspace, state.vaultAuthorizationEpoch == epoch,
              Date().timeIntervalSince(issued) < 120,
              UserDefaults.standard.string(forKey: KelvinSessionStore.pendingDeletionKey) == nil,
              UserDefaults.standard.string(forKey: KelvinSessionStore.pendingSignoutKey) == nil else { throw KelvinError.denied }
    }
    func checkProvider(owner account: String) throws {
        guard let state = owner, state.session.account.id == account, !state.passOfflineMode else { throw KelvinError.denied }
        try check(state)
    }
}

@MainActor enum KelvinQuickActivity {
    static func begin() async -> Activity<KelvinQuickActivityAttributes>? {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return nil }
        for old in Activity<KelvinQuickActivityAttributes>.activities where (old.content.staleDate ?? .distantFuture) < Date() { await old.end(nil, dismissalPolicy: .immediate) }
        return try? Activity.request(attributes: KelvinQuickActivityAttributes(), content: .init(state: .init(phase: .working), staleDate: Date().addingTimeInterval(120)), pushType: nil)
    }
    static func finish(_ activity: Activity<KelvinQuickActivityAttributes>?, success: Bool) async {
        await activity?.end(.init(state: .init(phase: success ? .done : .failed), staleDate: nil), dismissalPolicy: success ? .after(Date().addingTimeInterval(10)) : .immediate)
    }
}
