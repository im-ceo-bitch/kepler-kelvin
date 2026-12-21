import Foundation
import SwiftUI
import SafariServices
import Network
import Security
import CryptoKit
import UIKit

private final class PassSIWCNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// Apple's browser UI keeps the app's loopback listener available during sign-in.
/// No embedded credential form, no access to browser cookies, no remote gateway.
@MainActor final class PassSIWCBrowser: NSObject, SFSafariViewControllerDelegate {
    private var listener: NWListener?
    private var safari: SFSafariViewController?
    private var pending: CheckedContinuation<(URL, PassSIWCConfiguration), Error>?
    private var attempt: UUID?
    private var timeout: Task<Void,Never>?
    private var presentationJob: Task<Void,Never>?
    private var dismissingBrowser = false
    private var listenerReady = false
    private var dismissalID: UUID?
    private var dismissalCompletion: (() -> Void)?
    private var dismissalWatchdog: Task<Void, Never>?
    var isPresenting: Bool { safari != nil || dismissingBrowser }
    private var peers: [UUID:NWConnection] = [:]
    private var config: PassSIWCConfiguration?
    private var expectedState = ""
    private func finish(_ result: Result<(URL,PassSIWCConfiguration),Error>, id: UUID) {
        guard attempt == id, let continuation=pending else {return}
        attempt=nil; pending=nil; timeout?.cancel(); timeout=nil
        presentationJob?.cancel(); presentationJob=nil
        listener?.cancel(); listener=nil; listenerReady=false
        for peer in peers.values {peer.cancel()}; peers.removeAll()
        let browser=safari; safari=nil; config=nil; expectedState=""
        if let browser, browser.presentingViewController != nil {
            dismissingBrowser = true
            let closing = UUID()
            dismissalID = closing
            dismissalCompletion = { continuation.resume(with: result) }
            dismissalWatchdog = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                self?.completeDismissal(closing)
            }
            browser.dismiss(animated:true) { [weak self] in self?.completeDismissal(closing) }
        } else {continuation.resume(with:result)}
    }
    private func completeDismissal(_ id: UUID) {
        guard dismissalID == id else { return }
        dismissalWatchdog?.cancel(); dismissalWatchdog = nil
        dismissalID = nil; dismissingBrowser = false
        let resume = dismissalCompletion; dismissalCompletion = nil; resume?()
    }
    func cancel() {if let id=attempt {finish(.failure(CancellationError()),id:id)}}
    func safariViewControllerDidFinish(_ controller:SFSafariViewController) {
        if controller === safari,let id=attempt {finish(.failure(PassChatGPTError(code:"AUTH_CANCELLED")),id:id)}
    }
    // Use the window of the actual button, not a global key-window snapshot.
    // UIKit can temporarily have no key window during keyboard or sheet transitions.
    private func presenter(preferredWindow: UIWindow?) -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        let visible = scenes.flatMap(\.windows).filter { !$0.isHidden && $0.alpha > 0 && $0.windowLevel == .normal && $0.rootViewController != nil }
        let window: UIWindow?
        if let preferredWindow {
            guard visible.contains(where: { $0 === preferredWindow }) else { return nil }
            window = preferredWindow
        } else { window = visible.first(where: \.isKeyWindow) ?? visible.first }
        guard let window, var top = window.rootViewController else { return nil }
        while let next = top.presentedViewController {
            guard !next.isBeingDismissed, !next.isBeingPresented else { return nil }
            top = next
        }
        guard !(top is UIAlertController), !top.isBeingDismissed, !top.isBeingPresented,
              top.transitionCoordinator == nil, top.viewIfLoaded?.window === window else { return nil }
        return top
    }
    private func presentBrowser(id: UUID, preferredWindow: UIWindow?, clientID: String, state: String, nonce: String, challenge: String, hostID: String, idTokenHint: String?, requestConsent: Bool) async {
        // .ready may arrive during a UI transition. Await readiness rather than fail immediately.
        var portWasAvailable = false
        for _ in 0..<80 {
            guard attempt == id, !Task.isCancelled else { return }
            if listenerReady, let port = listener?.port?.rawValue, port != 0 {
                portWasAvailable = true
                if let presenter = presenter(preferredWindow: preferredWindow) {
                    do {
                        let c = try PassSIWCConfiguration.loopback(port: port, clientID: clientID)
                        let url = try c.authorizationURL(state: state, nonce: nonce, challenge: challenge, hostID: hostID, idTokenHint: idTokenHint, requestConsent: requestConsent)
                        config = c
                        let controller = SFSafariViewController(url: url)
                        controller.delegate = self
                        controller.modalPresentationStyle = .formSheet
                        controller.isModalInPresentation = true
                        safari = controller
                        presenter.present(controller, animated: true)
                        // UIKit can reject a presentation without throwing. Verify it actually attached.
                        for _ in 0..<40 {
                            guard attempt == id, !Task.isCancelled else { return }
                            if controller.viewIfLoaded?.window != nil, controller.presentingViewController != nil { return }
                            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                        }
                        finish(.failure(PassChatGPTError(code: "AUTH_PRESENTATION_FAILED", diagnostic: "BROWSER_PRESENTATION · AUTH_PRESENTATION_FAILED")), id: id)
                        return
                    } catch { finish(.failure(error), id: id); return }
                }
            }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        let code = portWasAvailable ? "AUTH_PRESENTATION_WINDOW_UNAVAILABLE" : "AUTH_LISTENER_PORT_UNAVAILABLE"
        let stage = portWasAvailable ? "BROWSER_PRESENTATION" : "LOOPBACK_LISTENER"
        finish(.failure(PassChatGPTError(code: code, diagnostic: stage + " · " + code)), id: id)
    }
    func open(clientID:String, state:String, nonce:String, challenge:String, hostID:String, idTokenHint:String?, requestConsent: Bool, preferredWindow: UIWindow?) async throws -> (URL,PassSIWCConfiguration) {
        guard attempt==nil, !dismissingBrowser else {throw PassChatGPTError(code:"STATE_BUSY")}
        try Task.checkCancellation()
        let parameters=NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        let server=try NWListener(using:parameters)
        let id=UUID(); attempt=id; listener=server; listenerReady=false; expectedState=state
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<(URL,PassSIWCConfiguration),Error>) in
                pending=continuation
                timeout=Task { @MainActor [weak self] in
                    do {try await Task.sleep(for:.seconds(300))} catch {return}
                    self?.finish(.failure(PassChatGPTError(code:"AUTH_TIMEOUT")),id:id)
                }
                server.stateUpdateHandler = { [weak self] status in
                    Task { @MainActor in
                        guard let self, self.attempt==id else{return}
                        switch status {
                        case .ready: self.listenerReady = true
                        case .failed:
                            self.finish(.failure(PassChatGPTError(code: "AUTH_LISTENER_FAILURE", diagnostic: "LOOPBACK_LISTENER · AUTH_LISTENER_FAILURE")), id: id)
                        default:break
                        }
                    }
                }
                server.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in
                        guard let self,self.attempt==id,self.peers.count<8 else {connection.cancel();return}
                        let peer=UUID(); self.peers[peer]=connection; connection.start(queue:.main)
                        self.receive(connection,peer:peer,id:id,data:Data())
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for:.seconds(10));self?.closePeer(peer)
                        }
                    }
                }
                server.start(queue:.main)
                // Also bound listener readiness: .waiting may never deliver .ready.
                presentationJob = Task { @MainActor [weak self, weak preferredWindow] in
                    guard let self else { return }
                    await self.presentBrowser(id: id, preferredWindow: preferredWindow, clientID: clientID, state: state, nonce: nonce, challenge: challenge, hostID: hostID, idTokenHint: idTokenHint, requestConsent: requestConsent)
                }
                if Task.isCancelled {cancel()}
            }
        },onCancel:{Task { @MainActor [weak self] in if self?.attempt==id {self?.cancel()} }})
    }
    private func closePeer(_ peer:UUID) {peers.removeValue(forKey:peer)?.cancel()}
    private func receive(_ connection:NWConnection,peer:UUID,id:UUID,data:Data) {
        connection.receive(minimumIncompleteLength:1,maximumLength:8192) { [weak self] chunk,_,complete,error in
            Task { @MainActor in
                guard let self,self.attempt==id,self.peers[peer] != nil else {connection.cancel();return}
                var buffer=data; if let chunk {buffer.append(chunk)}
                guard buffer.count<=32768,error==nil else {self.closePeer(peer);return}
                if buffer.range(of:Data([13,10,13,10])) == nil {
                    if complete {self.closePeer(peer)} else {self.receive(connection,peer:peer,id:id,data:buffer)};return
                }
                var result:Result<(URL,PassSIWCConfiguration),Error>?
                if let config=self.config,let url=try? config.httpCallback(buffer) {
                    do {_=try config.registration(from:url,state:self.expectedState);result = .success((url,config))}
                    catch let e as PassChatGPTError where config.matchesAttempt(url,state:self.expectedState) {result = .failure(PassSIWCDiagnostics.local(.browser,e))}
                    catch {}
                }
                let accepted: Bool
                if case .success? = result { accepted = true } else { accepted = false }
                let text=accepted ? "Return to Kelvin." : "Invalid callback."
                let reply="HTTP/1.1 \(accepted ? "200 OK" : "400 Bad Request")\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(text.utf8.count)\r\n\r\n\(text)"
                // Consume a valid callback exactly once, before any asynchronous write completes.
                if let result {
                    self.config=nil
                    connection.send(content:Data(reply.utf8),completion:.contentProcessed { _ in
                        Task { @MainActor [weak self] in self?.finish(result,id:id) }
                    })
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for:.milliseconds(500));self?.finish(result,id:id)
                    }
                }
                else {connection.send(content:Data(reply.utf8),completion:.contentProcessed { _ in Task { @MainActor [weak self] in self?.closePeer(peer) } })}
            }
        }
    }
}

private struct PassSIWCCredential: Codable, Sendable {
    let clientID: String
    let redirect: String
    let subject: String
    let email: String?
    let idToken: String?
    let access: String
    let refresh: String
    let scope: String
    let expiry: Date
    // Old profiles decode without this field. Only a confirmed terminal refresh
    // error sets it; the revoked tokens are replaced by an identity-only record.
    var renewalRequired: Bool? = nil
    var connectionID: UUID? = nil
}

private struct PassSIWCTokens: Decodable {
    let access_token: String
    let refresh_token: String?
    let id_token: String?
    let token_type: String
    let expires_in: Double
    let scope: String?
}

/// The owner is explicit for every read/write, including writes after an await.
/// A late OAuth/refresh callback can never address the next Kelvin account.
private enum PassSIWCKeychain {
    private static func query(owner: String, entry: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.kelvin.ac.siwc.v1." + owner,
         kSecAttrAccount as String: entry]
    }
    private static func readData(owner: String, entry: String) throws -> Data? {
        var q = query(owner: owner, entry: entry)
        q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, data.count <= 256_000 else { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
        return data
    }
    static func read(owner: String) throws -> PassSIWCCredential? {
        guard let data = try readData(owner: owner, entry: "account") else { return nil }
        guard let value = try? JSONDecoder().decode(PassSIWCCredential.self, from: data) else { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
        return value
    }
    static func registration(owner: String) throws -> String? {
        guard let data = try readData(owner: owner, entry: "registration") else { return nil }
        guard let value = String(data: data, encoding: .utf8), PassSIWCConfiguration.issuedID(value) else { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
        return value
    }
    static func saveRegistration(_ value: String, owner: String) throws {
        guard PassSIWCConfiguration.issuedID(value) else { throw PassChatGPTError(code: "INVALID_CALLBACK") }
        try saveData(Data(value.utf8), owner: owner, entry: "registration")
    }
    static func readSnapshot(owner: String) throws -> PassSIWCModelSnapshot? {
        guard let data = try readData(owner: owner, entry: "model-snapshot-v1") else { return nil }
        // A damaged non-secret model catalog can be retrieved again.
        return try? JSONDecoder().decode(PassSIWCModelSnapshot.self, from: data)
    }
    static func saveSnapshot(_ value: PassSIWCModelSnapshot, owner: String) throws {
        try saveData(JSONEncoder().encode(value), owner: owner, entry: "model-snapshot-v1")
    }
    static func save(_ value: PassSIWCCredential, owner: String) throws {
        try saveData(JSONEncoder().encode(value), owner: owner, entry: "account")
    }
    private static func saveData(_ data: Data, owner: String, entry: String) throws {
        guard data.count <= 256_000 else { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
        let base = query(owner: owner, entry: entry)
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let result = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            var q = base; attributes.forEach { q[$0.key] = $0.value }
            guard SecItemAdd(q as CFDictionary, nil) == errSecSuccess else { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
        } else if result != errSecSuccess { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
    }
    static func removeSnapshot(owner: String) throws {
        try remove(owner: owner, entry: "model-snapshot-v1")
    }
    static func removeSession(owner: String) throws {
        // Revoking renewable tokens does not delete the issued OAuth registration.
        try remove(owner: owner, entry: "account")
        try removeSnapshot(owner: owner)
    }
    private static func remove(owner: String, entry: String) throws {
        let result = SecItemDelete(query(owner: owner, entry: entry) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
    }
}

@MainActor final class PassSIWCAccount: ObservableObject {
    static let shared = PassSIWCAccount()
    static let selectionKey = "kelvin.direct.chatgpt.route.v1"

    // Presentation reads only this scoped in-memory metadata; no Keychain IO in body.
    private struct Profile {
        let clientID: String
        let subject: String
        let email: String?
        let planGranted: Bool
        let renewalRequired: Bool
        let expiry: Date
        init(_ value: PassSIWCCredential) {
            clientID = value.clientID; subject = value.subject; email = value.email
            planGranted = PassSIWCConfiguration.hasPlanScope(value.scope)
            renewalRequired = value.renewalRequired == true
            expiry = value.expiry
        }
    }
    private struct Context: Equatable {
        let owner: String
        let generation: UUID
    }
    private enum Operation: Equatable { case signIn, restore, verify, signOut }
    private struct ManagementFlight {
        let id: UUID
        let kind: Operation
        let task: Task<String?, Error>
    }
    private struct RefreshFlight {
        let id: UUID
        let task: Task<PassSIWCCredential, Error>
    }
    private let browser = PassSIWCBrowser()
    private let session: URLSession
    private var owner: String?
    private var generation = UUID()
    private var profile: Profile?
    private var registrationID: String?
    private var storageReady = false
    private var models: [String] = []
    private var contextLimits: [String: Int] = [:]
    private var verifiedModel: String?
    private var verifiedSubject: String?
    private var testedModel: String?
    private var lastCatalogCheck: Date?
    private var lastRestoreFailure: Date?
    private var forceRefresh = false
    private var refreshWriteFailed = false
    private var blockingFailure: PassChatGPTError?
    private var managementFlight: ManagementFlight?
    private var refreshFlight: RefreshFlight?
    private var inferenceID: UUID?
    private var inferenceJob: Task<String, Error>?

    @Published private(set) var connectionStage = "NOT_CHECKED"
    @Published private(set) var connectionRevision = UUID()
    @Published private(set) var lastFailure: PassChatGPTError?
    var isRestoring: Bool { managementFlight?.kind == .restore }
    var isManaging: Bool { managementFlight != nil }
    var isInferring: Bool { inferenceID != nil }
    var isBrowserPresenting: Bool { browser.isPresenting }
    private var currentOwner: String? { UserDefaults.standard.string(forKey: "kelvin.identity.scope") }
    private var visibleProfile: Profile? {
        guard let owner, currentOwner == owner, UIApplication.shared.isProtectedDataAvailable else { return nil }
        return profile
    }
    var connected: Bool { visibleProfile != nil }
    var hasRegistration: Bool { currentOwner == owner && registrationID != nil }
    var email: String? { visibleProfile?.email }
    var requiresConsent: Bool { visibleProfile?.renewalRequired == true }
    var planPermissionRequired: Bool { visibleProfile.map { !$0.planGranted } ?? false }
    var needsStorageRetry: Bool { currentOwner != nil && (!storageReady || owner != currentOwner) }
    var inferenceTested: Bool { status().confirmedModel.map { $0 == testedModel } ?? false }
    var requestBlocked: Bool { blockingFailure != nil }
    var recoveryFailure: PassChatGPTError? { lastFailure ?? blockingFailure }
    private func recordFailure(_ error: PassChatGPTError) {
        lastFailure = error
        if ["USAGE_LIMIT", "PLAN_ACCESS_DENIED", "CLIENT_CONFIGURATION_REQUIRED", "MODEL_UNAVAILABLE"].contains(error.code) { blockingFailure = error }
    }


    private init() {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.urlCredentialStorage = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 25; c.timeoutIntervalForResource = 55
        session = URLSession(configuration: c, delegate: PassSIWCNoRedirect(), delegateQueue: nil)
    }
    private static func validToken(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 64_000 && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }
    }
    private func publishConnection() { connectionRevision = UUID() }
    private func context() throws -> Context {
        guard let owner else { throw PassChatGPTError(code: "AUTH_EXPIRED") }
        let value = Context(owner: owner, generation: generation)
        try requireContext(value)
        return value
    }
    private func isCurrent(_ context: Context) -> Bool { context.generation == generation && context.owner == owner && context.owner == currentOwner }
    private func requireContext(_ context: Context) throws {
        try Task.checkCancellation()
        guard isCurrent(context), UIApplication.shared.isProtectedDataAvailable,
              KelvinSessionStore.read()?.account.id == context.owner else { throw PassChatGPTError(code: "AUTH_EXPIRED") }
    }
    private func requireOnline(_ context: Context) throws {
        try requireContext(context)
        guard !UserDefaults.standard.bool(forKey: "kelvin.vault.offline." + context.owner) else { throw PassChatGPTError(code: "OFFLINE_MODE") }
    }
    private func credential(_ context: Context) throws -> PassSIWCCredential? {
        try requireContext(context)
        guard let value = try PassSIWCKeychain.read(owner: context.owner) else { return nil }
        guard PassSIWCConfiguration.issuedID(value.clientID),
              let config = try? PassSIWCConfiguration(clientID: value.clientID, redirect: value.redirect),
              config.redirect.host == "127.0.0.1", !value.subject.isEmpty, value.subject.utf8.count <= 4096,
              value.renewalRequired == true || (Self.validToken(value.access) && (value.refresh.isEmpty || Self.validToken(value.refresh))),
              value.idToken.map(Self.validToken) ?? true else { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
        return value
    }
    private func clearCatalog() {
        models = []; contextLimits = [:]; verifiedModel = nil; verifiedSubject = nil; testedModel = nil; lastCatalogCheck = nil
    }
    private func loadStoredProfile() throws {
        let context = try context()
        let value = try credential(context)
        let registered = try PassSIWCKeychain.registration(owner: context.owner)
        let saved = try PassSIWCKeychain.readSnapshot(owner: context.owner)
        clearCatalog()
        profile = value.map(Profile.init)
        registrationID = value?.clientID ?? registered
        if refreshWriteFailed, let value {
            try markRenewalRequired(value, context: context)
            refreshWriteFailed = false
        }
        if let value, value.renewalRequired != true, let saved,
           saved.matches(subject: value.subject, clientID: value.clientID, connectionID: value.connectionID),
           saved.requiresConsent == true {
            try markRenewalRequired(value, context: context)
        }
        if let value, !requiresConsent, value.renewalRequired != true, PassSIWCConfiguration.hasPlanScope(value.scope),
           let saved, saved.matches(subject: value.subject, clientID: value.clientID, connectionID: value.connectionID),
           saved.requiresConsent != true {
            models = saved.models
            contextLimits = saved.limits.filter { models.contains($0.key) && (4096...2_000_000).contains($0.value) }
            verifiedModel = saved.selected; verifiedSubject = value.subject; lastCatalogCheck = saved.checkedAt
            if saved.testedModel == saved.selected { testedModel = saved.selected }
        }
        storageReady = true
        connectionStage = requiresConsent ? "AUTH_EXPIRED" : planPermissionRequired ? "PLAN_PERMISSION_REQUIRED" : connected ? "ACCOUNT_SAVED" : "DISCONNECTED"
        lastFailure = nil
        publishConnection()
    }
    func retryStorage() {
        guard !isManaging, !isInferring else { return }
        if owner != currentOwner { resetForKelvinIdentity(); return }
        do { try loadStoredProfile() }
        catch {
            storageReady = false; profile = nil; clearCatalog()
            lastFailure = PassSIWCDiagnostics.local(.keychain, error)
            connectionStage = "KEYCHAIN_FAILURE"; publishConnection()
        }
    }
    func resetForKelvinIdentity() {
        generation = UUID()
        managementFlight?.task.cancel(); managementFlight = nil
        refreshFlight?.task.cancel(); refreshFlight = nil
        inferenceJob?.cancel(); inferenceJob = nil; inferenceID = nil
        browser.cancel()
        owner = currentOwner; profile = nil; registrationID = nil; storageReady = false
        clearCatalog(); forceRefresh = false; refreshWriteFailed = false; blockingFailure = nil; lastRestoreFailure = nil; lastFailure = nil
        connectionStage = "NOT_CHECKED"
        if owner != nil, UIApplication.shared.isProtectedDataAvailable { retryStorage() }
        else { publishConnection() }
    }
    func cancelLogin() {
        managementFlight?.task.cancel()
        browser.cancel()
    }
    // Background or explicit offline mode stops interactive/network work, not the
    // saved registration. A shared rotating refresh may finish persisting its result.
    func suspendNetwork(owner: String) {
        guard owner == self.owner else { return }
        cancelLogin()
        inferenceJob?.cancel()
    }
    private func finishManagement(_ id: UUID) {
        guard managementFlight?.id == id else { return }
        managementFlight = nil; publishConnection()
    }
    private func manage(_ kind: Operation, _ work: @escaping @MainActor (Context) async throws -> String?) async throws -> String? {
        guard managementFlight == nil, inferenceID == nil else { throw PassChatGPTError(code: "STATE_BUSY") }
        if !storageReady { retryStorage() }
        guard storageReady else { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
        let context = try context(), id = UUID()
        if kind != .signOut { try requireOnline(context) }
        lastFailure = nil
        let task = Task { @MainActor () throws -> String? in
            defer { self.finishManagement(id) }
            do {
                let result = try await work(context)
                try self.requireContext(context)
                return result
            } catch {
                if self.isCurrent(context), self.managementFlight?.id == id,
                   (!Task.isCancelled && !(error is CancellationError) || kind == .signOut && (error as? PassChatGPTError)?.code == "REVOCATION_UNCONFIRMED") {
                    self.recordFailure((error as? PassChatGPTError) ?? PassSIWCDiagnostics.local(.keychain, error))
                    if kind == .restore { self.lastRestoreFailure = Date() }
                    self.connectionStage = self.lastFailure?.code ?? "CONNECTION_FAILED"
                    self.publishConnection()
                }
                throw error
            }
        }
        managementFlight = .init(id: id, kind: kind, task: task)
        publishConnection()
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    private func persistSelection(_ value: PassSIWCCredential, context: Context) throws {
        try requireContext(context)
        guard let selected = verifiedModel, verifiedSubject == value.subject, models.contains(selected) else { return }
        try PassSIWCKeychain.saveSnapshot(.init(subject: value.subject, clientID: value.clientID, models: models, limits: contextLimits, selected: selected, checkedAt: lastCatalogCheck ?? .distantPast, requiresConsent: value.renewalRequired, testedModel: testedModel, connectionID: value.connectionID), owner: context.owner)
    }
    func selectModel(_ model: String) {
        guard !isManaging, !isInferring, !requestBlocked, !requiresConsent, !planPermissionRequired,
              models.contains(model), PassChatGPTStatus.validModel(model),
              let context = try? context(), let value = try? credential(context), verifiedSubject == value.subject else { return }
        let previous = verifiedModel, previousTest = testedModel
        verifiedModel = model; if testedModel != model { testedModel = nil }
        do { try persistSelection(value, context: context); publishConnection() }
        catch {
            verifiedModel = previous; testedModel = previousTest
            lastFailure = PassSIWCDiagnostics.local(.keychain, error); publishConnection()
        }
    }
    func contextTokens(for model: String) -> Int? {
        guard status().confirmedModel == model else { return nil }
        return contextLimits[model]
    }
    func status() -> PassChatGPTStatus {
        guard storageReady, visibleProfile != nil else { return .init(state: "disconnected", code: needsStorageRetry ? "KEYCHAIN_FAILURE" : "DISCONNECTED", models: []) }
        if requiresConsent { return .init(state: "unknown", code: "AUTH_EXPIRED", models: []) }
        if planPermissionRequired { return .init(state: "unknown", code: "PLAN_PERMISSION_REQUIRED", models: []) }
        if requestBlocked { return .init(state: "unverified", code: blockingFailure?.code ?? "TEST_REQUIRED", models: models, model: verifiedModel) }
        if let model = verifiedModel, verifiedSubject == visibleProfile?.subject, models.contains(model) {
            return .init(state: "connected", code: "VERIFIED", models: models, model: model)
        }
        return .init(state: "unknown", code: "TEST_REQUIRED", models: models)
    }
    func restoreConnection(force: Bool = false) async {
        if owner != currentOwner { resetForKelvinIdentity() }
        if !storageReady { retryStorage() }
        guard connected, !requiresConsent, !planPermissionRequired, !isManaging, !isInferring, storageReady,
              let owner, !UserDefaults.standard.bool(forKey: "kelvin.vault.offline." + owner) else { return }
        if !force {
            // Do not loop through OAuth or probes for permission/limit errors.
            guard !requestBlocked else { return }
            if let failed = lastRestoreFailure, Date().timeIntervalSince(failed) < 45 { return }
            if let checked = lastCatalogCheck, Date().timeIntervalSince(checked) < 300,
               let value = visibleProfile, value.expiry.timeIntervalSinceNow > 90, !forceRefresh { return }
        }
        do {
            _ = try await manage(.restore) { context in
                try await self.verifySaved(preferred: self.verifiedModel, probe: false, allowFallback: true, context: context)
            }
        } catch { /* manage retains the sanitized, retryable failure and existing credentials. */ }
    }
    private func random() throws -> String {var b=[UInt8](repeating:0,count:32);let status=b.withUnsafeMutableBytes{SecRandomCopyBytes(kSecRandomDefault,$0.count,$0.baseAddress!)};guard status==errSecSuccess else{throw PassChatGPTError(code:"AUTH_RANDOM_FAILURE")};return PassSIWCConfiguration.base64URL(Data(b))}
    private func hostID()->String {let key="kelvin.direct.siwc.host.v1";if let saved=UserDefaults.standard.string(forKey:key),saved.hasPrefix("urn:uuid:"),UUID(uuidString:String(saved.dropFirst(9))) != nil{return saved};let value="urn:uuid:"+UUID().uuidString.lowercased();UserDefaults.standard.set(value,forKey:key);return value}
    private func atStage<T>(_ stage:PassSIWCDiagnostics.Stage, _ work:() async throws -> T) async throws -> T {
        if isManaging { connectionStage = stage.rawValue }
        do {return try await work()} catch is CancellationError {throw CancellationError()} catch {if Task.isCancelled {throw CancellationError()};throw PassSIWCDiagnostics.local(stage,error)}
    }
    private func errorBody(_ bytes:URLSession.AsyncBytes) async throws -> Data {
        var data=Data();for try await byte in bytes {try Task.checkCancellation();guard data.count<16_384 else{return Data()};data.append(byte)};return data
    }
    private func checkedData(_ request:URLRequest, stage:PassSIWCDiagnostics.Stage, limit:Int=256_000, allowEmpty:Bool=false) async throws -> Data {
        let (bytes,response)=try await session.bytes(for:request)
        guard let http=response as? HTTPURLResponse else{throw PassChatGPTError(code:"NETWORK_FAILURE")}
        if allowEmpty && http.statusCode==204{return Data()}
        guard http.statusCode==200 else{let body=(try? await errorBody(bytes)) ?? Data();try Task.checkCancellation();let failure=PassSIWCDiagnostics.http(stage,status:http.statusCode,body:body);let requestID=http.value(forHTTPHeaderField:"x-request-id").flatMap { $0.range(of:"^req_[A-Za-z0-9_-]{1,100}$",options:.regularExpression) == nil ? nil : $0 };throw PassChatGPTError(code:failure.code,diagnostic:[failure.diagnostic,requestID].compactMap{$0}.joined(separator:" · "))}
        guard response.expectedContentLength<=Int64(limit) else{throw PassChatGPTError(code:"INVALID_SERVER_RESPONSE",diagnostic:stage.rawValue+" · HTTP 200 · BODY_TOO_LARGE")};var data=Data();for try await byte in bytes {try Task.checkCancellation();guard data.count<limit else{throw PassChatGPTError(code:"INVALID_SERVER_RESPONSE",diagnostic:stage.rawValue+" · HTTP 200 · BODY_TOO_LARGE")};data.append(byte)};return data
    }
    private func exchange(_ form:[String:String]) async throws -> PassSIWCTokens {
        let stage:PassSIWCDiagnostics.Stage=form["grant_type"]=="refresh_token" ? .refresh : .tokenExchange
        return try await atStage(stage) {
            var req=URLRequest(url:URL(string:"https://auth.openai.com/api/accounts/oauth/token")!);req.httpMethod="POST";req.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type");req.setValue("application/json",forHTTPHeaderField:"Accept");req.httpBody=PassSIWCConfiguration.form(form)
            let result=try JSONDecoder().decode(PassSIWCTokens.self,from:try await checkedData(req,stage:stage))
            guard result.token_type.lowercased()=="bearer", Self.validToken(result.access_token), result.refresh_token.map(Self.validToken) ?? true, result.id_token.map(Self.validToken) ?? true, result.scope.map({ $0.utf8.count <= 4096 }) ?? true, result.expires_in.isFinite,result.expires_in>0,result.expires_in<=31_536_000 else{throw PassChatGPTError(code:"INVALID_TOKEN")};return result
        }
    }
    private func verifyIdentity(_ token:String, config:PassSIWCConfiguration, nonce:String) async throws -> (String,String?) {
        let parts=token.split(separator:".",omittingEmptySubsequences:false).map(String.init)
        guard token.utf8.count<=64_000,parts.count==3,let hd=PassSIWCConfiguration.decodeBase64(parts[0]),let pd=PassSIWCConfiguration.decodeBase64(parts[1]),let sig=PassSIWCConfiguration.decodeBase64(parts[2]),let header=try JSONSerialization.jsonObject(with:hd) as? [String:Any],header["alg"] as? String=="RS256",let kid=header["kid"] as? String,!kid.isEmpty,let claims=try JSONSerialization.jsonObject(with:pd) as? [String:Any] else{throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        let data=try await checkedData(URLRequest(url:URL(string:"https://auth.openai.com/.well-known/jwks.json")!),stage:.identity)
        guard let obj=try JSONSerialization.jsonObject(with:data) as? [String:Any],let keys=obj["keys"] as? [[String:Any]] else{throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        let matches=keys.filter{($0["kid"] as? String)==kid}
        guard matches.count==1,let jwk=matches.first,jwk["kty"] as? String=="RSA",(jwk["alg"] as? String ?? "RS256")=="RS256",(jwk["use"] as? String ?? "sig")=="sig",(jwk["key_ops"] as? [String] ?? ["verify"]).contains("verify"),let n=jwk["n"] as? String,let e=jwk["e"] as? String,let modulus=PassSIWCConfiguration.decodeBase64(n),let exponent=PassSIWCConfiguration.decodeBase64(e),let der=PassSIWCConfiguration.rsaPKCS1(modulus:modulus,exponent:exponent) else{throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        let attrs:[String:Any]=[kSecAttrKeyType as String:kSecAttrKeyTypeRSA,kSecAttrKeyClass as String:kSecAttrKeyClassPublic];guard let key=SecKeyCreateWithData(der as CFData,attrs as CFDictionary,nil),SecKeyVerifySignature(key,.rsaSignatureMessagePKCS1v15SHA256,Data((parts[0]+"."+parts[1]).utf8) as CFData,sig as CFData,nil) else{throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        let now=Date().timeIntervalSince1970;let audiences=(claims["aud"] as? [String]) ?? (claims["aud"] as? String).map{[$0]} ?? []
        guard claims["iss"] as? String==PassSIWCConfiguration.issuer,audiences.contains(config.clientID),audiences.count==1 || claims["azp"] as? String==config.clientID,claims["nonce"] as? String==nonce,let exp=claims["exp"] as? Double,exp.isFinite,exp>now-60,let iat=claims["iat"] as? Double,iat.isFinite,iat<=now+60,let sub=claims["sub"] as? String,!sub.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        if let nbf=claims["nbf"] as? Double,nbf>now+60 {throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        return (sub,claims["email"] as? String)
    }
    func signIn(preferredWindow: UIWindow? = nil, requestConsent: Bool = false) async throws -> String {
        guard UIApplication.shared.applicationState == .active else { throw PassChatGPTError(code: "AUTH_PRESENTATION_WINDOW_UNAVAILABLE") }
        let result = try await manage(.signIn) { context in
            // Reuse the latest rotating credentials if a prior restoration was cancelled.
            if let pending = self.refreshFlight { _ = try? await pending.task.value }
            try self.requireOnline(context)
            guard self.storageReady else { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
            let old = try self.credential(context)
            let state = try self.random(), nonce = try self.random(), verifier = try self.random()
            let challenge = PassSIWCConfiguration.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
            let client = old?.clientID ?? self.registrationID ?? PassSIWCConfiguration.dynamicClient
            let (callback, pending) = try await self.atStage(.browser) {
                try await self.browser.open(clientID: client, state: state, nonce: nonce, challenge: challenge,
                    hostID: self.hostID(), idTokenHint: old?.idToken, requestConsent: requestConsent, preferredWindow: preferredWindow)
            }
            try self.requireOnline(context)
            let registration = try pending.registration(from: callback, state: state)
            let config = try PassSIWCConfiguration(clientID: registration.clientID, redirect: pending.redirect.absoluteString)
            // A failed code exchange must not allocate another registration on retry.
            try self.requireContext(context)
            try PassSIWCKeychain.saveRegistration(config.clientID, owner: context.owner)
            self.registrationID = config.clientID
            let tokens = try await self.exchange(["grant_type": "authorization_code", "client_id": config.clientID,
                "redirect_uri": config.redirect.absoluteString, "code_verifier": verifier, "code": registration.code,
                "resource": PassSIWCConfiguration.resource])
            try self.requireOnline(context)
            guard let idToken = tokens.id_token else { throw PassChatGPTError(code: "INVALID_ID_TOKEN") }
            let (subject, email) = try await self.atStage(.identity) {
                try await self.verifyIdentity(idToken, config: config, nonce: nonce)
            }
            try self.requireOnline(context)
            guard old == nil || (old?.subject == subject && old?.clientID == config.clientID) else { throw PassChatGPTError(code: "ACCOUNT_MISMATCH") }
            let scope = tokens.scope ?? ""
            let hasPlan = PassSIWCConfiguration.hasPlanScope(scope)
            let refresh = tokens.refresh_token ?? ""
            // The user can approve identity without approving their plan. Keep
            // that verified identity, but never infer without the full grant.
            if hasPlan && refresh.isEmpty { throw PassChatGPTError(code: "INVALID_TOKEN") }
            let value = PassSIWCCredential(clientID: config.clientID, redirect: config.redirect.absoluteString,
                subject: subject, email: email, idToken: idToken, access: tokens.access_token,
                refresh: refresh, scope: scope, expiry: Date().addingTimeInterval(tokens.expires_in), connectionID: UUID())
            let preferred = old?.subject == subject && old?.clientID == config.clientID ? self.verifiedModel : nil
            // Replace the complete token set before unrelated catalog/inference IO.
            try self.requireContext(context)
            try PassSIWCKeychain.save(value, owner: context.owner)
            self.profile = Profile(value); self.clearCatalog(); self.forceRefresh = false; self.blockingFailure = nil; self.refreshWriteFailed = false
            self.lastRestoreFailure = nil
            UserDefaults.standard.set("direct", forKey: Self.selectionKey)
            // A prior catalog can never survive a newly issued credential without validation.
            try PassSIWCKeychain.removeSnapshot(owner: context.owner)
            self.connectionStage = hasPlan ? "ACCOUNT_SAVED" : "PLAN_PERMISSION_REQUIRED"
            self.publishConnection()
            guard hasPlan else { throw PassChatGPTError(code: "PLAN_PERMISSION_REQUIRED") }
            return try await self.verifySaved(preferred: preferred, probe: true, allowFallback: true, context: context)
        }
        guard let result else { throw PassChatGPTError(code: "MODEL_UNAVAILABLE") }
        return result
    }

    private func markRenewalRequired(_ old: PassSIWCCredential, context: Context) throws {
        try requireContext(context)
        // Retain only the verified account/client mapping; unusable tokens are
        // not used again. No repeated refresh with a revoked rotating token.
        let revoked = PassSIWCCredential(clientID: old.clientID, redirect: old.redirect, subject: old.subject,
            email: old.email, idToken: nil, access: "", refresh: "", scope: old.scope,
            expiry: .distantPast, renewalRequired: true, connectionID: old.connectionID)
        profile = Profile(revoked); clearCatalog(); forceRefresh = false
        connectionStage = "AUTH_EXPIRED"; publishConnection()
        do { try PassSIWCKeychain.save(revoked, owner: context.owner) }
        catch {
            refreshWriteFailed = true; storageReady = false; publishConnection()
            throw error
        }
        try PassSIWCKeychain.removeSnapshot(owner: context.owner)
    }
    private func fresh(_ context: Context) async throws -> PassSIWCCredential {
        try requireOnline(context)
        guard storageReady, !refreshWriteFailed else { throw PassChatGPTError(code: "KEYCHAIN_FAILURE") }
        guard let old = try credential(context), old.renewalRequired != true, !requiresConsent else { throw PassChatGPTError(code: "AUTH_EXPIRED") }
        guard PassSIWCConfiguration.hasPlanScope(old.scope), !old.refresh.isEmpty else { throw PassChatGPTError(code: "PLAN_PERMISSION_REQUIRED") }
        // Join first, even if the previous token technically has time remaining.
        // A forced refresh may already be rotating it for another caller.
        if let flight = refreshFlight {
            let value = try await flight.task.value
            try requireOnline(context)
            return value
        }
        if !forceRefresh && old.expiry.timeIntervalSinceNow > 90 { return old }
        let id = UUID()
        let task = Task { @MainActor () throws -> PassSIWCCredential in
            defer { if self.refreshFlight?.id == id { self.refreshFlight = nil } }
            let token: PassSIWCTokens
            do {
                try self.requireOnline(context)
                token = try await self.exchange(["grant_type": "refresh_token", "client_id": old.clientID,
                                                 "refresh_token": old.refresh, "resource": PassSIWCConfiguration.resource])
            } catch let error as PassChatGPTError where error.code == "AUTH_EXPIRED" {
                if self.isCurrent(context) { try self.markRenewalRequired(old, context: context) }
                throw error
            }
            // Persist a successful rotation even if an individual waiter cancelled.
            // The operation itself is cancelled on identity changes.
            try self.requireContext(context)
            let scope = token.scope ?? old.scope
            guard let replacement = token.refresh_token, Self.validToken(replacement) else {
                // Never keep replaying a possibly consumed rotating refresh token.
                try self.markRenewalRequired(old, context: context)
                throw PassChatGPTError(code: "INVALID_TOKEN")
            }
            let value = PassSIWCCredential(clientID: old.clientID, redirect: old.redirect, subject: old.subject,
                email: old.email, idToken: old.idToken, access: token.access_token, refresh: replacement,
                scope: scope, expiry: Date().addingTimeInterval(token.expires_in), connectionID: old.connectionID)
            do { try PassSIWCKeychain.save(value, owner: context.owner) }
            catch {
                // The old refresh token may have been consumed; fail closed.
                // When Keychain is available again, retire it instead of reusing it.
                self.refreshWriteFailed = true; self.storageReady = false; self.clearCatalog()
                self.publishConnection()
                throw error
            }
            self.profile = Profile(value); self.forceRefresh = false
            if !PassSIWCConfiguration.hasPlanScope(scope) {
                self.clearCatalog()
                try PassSIWCKeychain.removeSnapshot(owner: context.owner)
                self.publishConnection()
                throw PassChatGPTError(code: "PLAN_PERMISSION_REQUIRED")
            }
            self.publishConnection()
            return value
        }
        refreshFlight = .init(id: id, task: task)
        let value = try await task.value
        try requireOnline(context)
        return value
    }

    private func catalog(_ value: PassSIWCCredential, context: Context) async throws -> (models: [String], limits: [String: Int]) {
        try requireOnline(context)
        return try await atStage(.catalog) {
            var req = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
            req.setValue("Bearer " + value.access, forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let data = try await checkedData(req, stage: .catalog, limit: 2_000_000)
            let available = try PassSIWCConfiguration.models(data)
            guard !available.isEmpty else { throw PassChatGPTError(code: "MODEL_UNAVAILABLE", diagnostic: "MODEL_CATALOG · HTTP 200 · NO_DISPLAYABLE_MODELS") }
            return (available, PassSIWCConfiguration.contextLimits(data, eligible: available))
        }
    }
    private func response(_ prompt: String, model: String, value: PassSIWCCredential, context: Context, webSearch: Bool = false, onEvent: (@Sendable (PassResponseEvent) -> Void)? = nil) async throws -> String {
        try requireOnline(context)
        let request = try PassSIWCInferenceTransport.request(prompt: prompt, model: model, access: value.access, webSearch: webSearch)
        do {
            let reply = try await PassSIWCInferenceTransport.execute(request, onEvent: onEvent)
            try requireOnline(context)
            return reply
        } catch let error as PassChatGPTError {
            if error.code == "AUTH_EXPIRED", isCurrent(context), !Task.isCancelled {
                // No automatic replay of an inference. The next explicit request
                // may renew access; catalog checks retry only once.
                forceRefresh = true; publishConnection()
            }
            throw error
        }
    }
    func verify(preferred: String? = nil) async throws -> String {
        let result = try await manage(.verify) { context in
            try await self.verifySaved(preferred: preferred, probe: true, allowFallback: preferred == nil, context: context)
        }
        guard let result else { throw PassChatGPTError(code: "MODEL_UNAVAILABLE") }
        return result
    }
    private func verifySaved(preferred: String?, probe: Bool, allowFallback: Bool, context: Context) async throws -> String {
        var value = try await fresh(context)
        let result: (models: [String], limits: [String: Int])
        do { result = try await catalog(value, context: context) }
        catch let error as PassChatGPTError where error.code == "AUTH_EXPIRED" {
            try requireOnline(context)
            forceRefresh = true
            value = try await fresh(context)
            result = try await catalog(value, context: context)
        }
        try requireOnline(context)
        if let preferred, !result.models.contains(preferred), !allowFallback {
            models = result.models; contextLimits = result.limits
            verifiedModel = nil; verifiedSubject = nil; testedModel = nil
            publishConnection()
            throw PassChatGPTError(code: "MODEL_UNAVAILABLE", diagnostic: "MODEL_CATALOG · SELECTED_MODEL_UNAVAILABLE")
        }
        guard let model = preferred.flatMap({ result.models.contains($0) ? $0 : nil }) ?? result.models.first else { throw PassChatGPTError(code: "MODEL_UNAVAILABLE") }
        // A passive catalog refresh may overlap an already-running chat. Do not
        // change its selected model or invalidate its receipt mid-response.
        if !probe, inferenceID != nil { return verifiedModel ?? model }
        models = result.models; contextLimits = result.limits
        if verifiedModel != model || verifiedSubject != value.subject { testedModel = nil }
        verifiedModel = model; verifiedSubject = value.subject; lastCatalogCheck = Date()
        try persistSelection(value, context: context)
        publishConnection()
        if probe {
            testedModel = nil
            try persistSelection(value, context: context)
            _ = try await atStage(.inference) {
                // This one fixed, non-private test runs only on explicit sign-in/test.
                try await response("Reply with exactly OK.", model: model, value: value, context: context)
            }
            try requireOnline(context)
            testedModel = model
            try persistSelection(value, context: context)
        }
        try requireOnline(context)
        if probe { blockingFailure = nil }
        lastRestoreFailure = nil; lastFailure = nil; connectionStage = "VERIFIED"; publishConnection()
        return model
    }
    func ask(model: String, prompt: String, operation: UUID, webSearch: Bool = false, onEvent: (@Sendable (PassResponseEvent) -> Void)? = nil, quickPermit: KelvinQuickPermit? = nil) async throws -> PassChatGPTStatus {
        guard inferenceID == nil, managementFlight == nil || isRestoring else { throw PassChatGPTError(code: "STATE_BUSY") }
        let context = try context()
        guard !UserDefaults.standard.bool(forKey: "kelvin.vault.offline." + context.owner) else { throw PassChatGPTError(code: "OFFLINE_MODE") }
        if let quickPermit { try quickPermit.checkProvider(owner: context.owner) }
        else { guard UIApplication.shared.applicationState == .active else { throw PassChatGPTError(code: "AUTH_EXPIRED") } }
        if let blockingFailure { throw blockingFailure }
        guard status().confirmedModel == model else { throw PassChatGPTError(code: "MODEL_UNAVAILABLE") }
        let id = UUID()
        inferenceID = id; publishConnection()
        defer {
            if inferenceID == id { inferenceID = nil; inferenceJob = nil; publishConnection() }
        }
        do {
            let value = try await fresh(context)
            try requireOnline(context)
            guard verifiedModel == model, verifiedSubject == value.subject, models.contains(model) else { throw PassChatGPTError(code: "MODEL_UNAVAILABLE") }
            if let quickPermit { try quickPermit.checkProvider(owner: context.owner) }
            else { guard UIApplication.shared.applicationState == .active else { throw PassChatGPTError(code: "AUTH_EXPIRED") } }
            let available = models
            let task = Task { @MainActor () throws -> String in
                try await self.response(prompt, model: model, value: value, context: context, webSearch: webSearch, onEvent: onEvent)
            }
            inferenceJob = task
            let reply = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
            try requireOnline(context)
            if verifiedModel == model, verifiedSubject == value.subject, testedModel != model {
                testedModel = model
                // Never lose an already completed chat because optional catalog
                // metadata could not be saved.
                try? persistSelection(value, context: context)
            }
            lastFailure = nil
            publishConnection()
            return .init(state: "connected", code: "VERIFIED", models: available, model: model, operation: operation.uuidString.lowercased(), reply: reply)
        } catch {
            if isCurrent(context), !Task.isCancelled, !(error is CancellationError) {
                recordFailure((error as? PassChatGPTError) ?? PassSIWCDiagnostics.local(.inference, error))
                publishConnection()
            }
            throw error
        }
    }

    func signOut() async throws {
        _ = try await manage(.signOut) { context in
            // Complete an already rotating refresh before revoking its replacement.
            if let pending = self.refreshFlight { _ = try? await pending.task.value }
            try self.requireContext(context)
            let old = try self.credential(context)
            // Disconnect locally first; never allow another request to use this
            // token set while remote revocation is in progress.
            do {
                if let old { try PassSIWCKeychain.saveRegistration(old.clientID, owner: context.owner) }
                try PassSIWCKeychain.removeSession(owner: context.owner)
            }
            catch {
                self.storageReady = false; self.profile = nil; self.clearCatalog(); self.publishConnection()
                throw error
            }
            self.profile = nil; self.clearCatalog(); self.forceRefresh = false; self.refreshWriteFailed = false; self.blockingFailure = nil; self.lastRestoreFailure = nil
            self.connectionStage = "DISCONNECTED"; self.publishConnection()
            guard let old, !old.refresh.isEmpty || !old.access.isEmpty else { return nil }
            let tokenToRevoke = old.refresh.isEmpty ? old.access : old.refresh
            let tokenHint = old.refresh.isEmpty ? "access_token" : "refresh_token"
            guard !UserDefaults.standard.bool(forKey: "kelvin.vault.offline." + context.owner) else {
                throw PassChatGPTError(code: "REVOCATION_UNCONFIRMED")
            }
            do {
                try self.requireOnline(context)
                let discovery = URLRequest(url: URL(string: "https://auth.openai.com/.well-known/openid-configuration")!)
                let data = try await self.checkedData(discovery, stage: .revocation)
                try self.requireOnline(context)
                guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      obj["issuer"] as? String == PassSIWCConfiguration.issuer,
                      let raw = obj["revocation_endpoint"] as? String, let c = URLComponents(string: raw),
                      c.scheme == "https", c.host == "auth.openai.com", c.user == nil, c.password == nil,
                      c.port == nil, c.query == nil, c.fragment == nil, let url = c.url else { throw PassChatGPTError(code: "REVOCATION_UNCONFIRMED") }
                var req = URLRequest(url: url)
                req.httpMethod = "POST"; req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                req.httpBody = PassSIWCConfiguration.form(["token": tokenToRevoke, "token_type_hint": tokenHint, "client_id": old.clientID])
                try self.requireOnline(context)
                _ = try await self.checkedData(req, stage: .revocation, allowEmpty: true)
            } catch { throw PassChatGPTError(code: "REVOCATION_UNCONFIRMED") }
            return nil
        }
    }
}
