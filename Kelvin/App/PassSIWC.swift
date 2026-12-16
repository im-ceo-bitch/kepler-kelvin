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
    var isPresenting: Bool { safari != nil || dismissingBrowser }
    private var peers: [UUID:NWConnection] = [:]
    private var config: PassSIWCConfiguration?
    private var expectedState = ""
    private func finish(_ result: Result<(URL,PassSIWCConfiguration),Error>, id: UUID) {
        guard attempt == id, let continuation=pending else {return}
        attempt=nil; pending=nil; timeout?.cancel(); timeout=nil
        presentationJob?.cancel(); presentationJob=nil
        listener?.cancel(); listener=nil
        for peer in peers.values {peer.cancel()}; peers.removeAll()
        let browser=safari; safari=nil; config=nil; expectedState=""
        if let browser, browser.presentingViewController != nil {
            dismissingBrowser = true
            browser.dismiss(animated:true) { [weak self] in
                self?.dismissingBrowser = false
                continuation.resume(with:result)
            }
        } else {continuation.resume(with:result)}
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
    private func presentBrowser(id: UUID, preferredWindow: UIWindow?, clientID: String, state: String, nonce: String, challenge: String, hostID: String, idTokenHint: String?) async {
        // .ready may arrive during a UI transition. Await readiness rather than fail immediately.
        var portWasAvailable = false
        for _ in 0..<80 {
            guard attempt == id, !Task.isCancelled else { return }
            if let port = listener?.port?.rawValue, port != 0 {
                portWasAvailable = true
                if let presenter = presenter(preferredWindow: preferredWindow) {
                    do {
                        let c = try PassSIWCConfiguration.loopback(port: port, clientID: clientID)
                        let url = try c.authorizationURL(state: state, nonce: nonce, challenge: challenge, hostID: hostID, idTokenHint: idTokenHint)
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
    func open(clientID:String, state:String, nonce:String, challenge:String, hostID:String, idTokenHint:String?, preferredWindow: UIWindow?) async throws -> (URL,PassSIWCConfiguration) {
        guard attempt==nil else {throw PassChatGPTError(code:"STATE_BUSY")}
        try Task.checkCancellation()
        let parameters=NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host:"127.0.0.1",port:.any)
        let server=try NWListener(using:parameters)
        let id=UUID(); attempt=id; listener=server; expectedState=state
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation { (continuation:CheckedContinuation<(URL,PassSIWCConfiguration),Error>) in
                pending=continuation
                timeout=Task { @MainActor [weak self] in
                    do {try await Task.sleep(for:.seconds(300))} catch {return}
                    self?.finish(.failure(PassChatGPTError(code:"AUTH_TIMEOUT")),id:id)
                }
                server.stateUpdateHandler = { [weak self, weak preferredWindow] status in
                    Task { @MainActor in
                        guard let self, self.attempt==id else{return}
                        switch status {
                        case .ready:
                            guard self.presentationJob == nil, self.safari == nil else { return }
                            self.presentationJob = Task { @MainActor [weak self, weak preferredWindow] in
                                guard let self else { return }
                                await self.presentBrowser(id: id, preferredWindow: preferredWindow, clientID: clientID, state: state, nonce: nonce, challenge: challenge, hostID: hostID, idTokenHint: idTokenHint)
                            }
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
    let clientID:String; let redirect:String; let subject:String; let email:String?
    let idToken:String?; let access:String; let refresh:String; let scope:String; let expiry:Date
}
private struct PassSIWCTokens: Decodable {
    let access_token:String; let refresh_token:String?; let id_token:String?; let token_type:String; let expires_in:Double; let scope:String?
}
private enum PassSIWCKeychain {
    static var query:[String:Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"com.kelvin.ac.siwc.v1" + (UserDefaults.standard.string(forKey: "kelvin.identity.scope").map { "." + $0 } ?? ""),kSecAttrAccount as String:"account"] }
    private static var registrationQuery:[String:Any] { var q=query; q[kSecAttrAccount as String]="registration"; return q }
    private static var snapshotQuery:[String:Any] { var q=query; q[kSecAttrAccount as String]="model-snapshot-v1"; return q }
    static func readSnapshot() -> PassSIWCModelSnapshot? { guard let data=readData(snapshotQuery) else{return nil};return try? JSONDecoder().decode(PassSIWCModelSnapshot.self,from:data) }
    static func saveSnapshot(_ value:PassSIWCModelSnapshot) throws { try saveData(JSONEncoder().encode(value),base:snapshotQuery) }
    private static func readData(_ base:[String:Any]) -> Data? {
        var q=base;q[kSecReturnData as String]=true;q[kSecMatchLimit as String]=kSecMatchLimitOne;var out:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&out)==errSecSuccess,let data=out as? Data,data.count<=128_000 else{return nil}
        return data
    }
    static func read() -> PassSIWCCredential? { guard let data=readData(query) else{return nil};return try? JSONDecoder().decode(PassSIWCCredential.self,from:data) }
    static func registration() -> String? { guard let data=readData(registrationQuery),let value=String(data:data,encoding:.utf8),PassSIWCConfiguration.issuedID(value) else{return nil};return value }
    static func saveRegistration(_ value:String) throws {
        guard PassSIWCConfiguration.issuedID(value) else{throw PassChatGPTError(code:"INVALID_CALLBACK")}
        try saveData(Data(value.utf8),base:registrationQuery)
    }
    static func save(_ value:PassSIWCCredential) throws {try saveData(JSONEncoder().encode(value),base:query)}
    private static func saveData(_ data:Data,base:[String:Any]) throws {
        guard data.count<=128_000 else {throw PassChatGPTError(code:"KEYCHAIN_FAILURE")}
        let attributes:[String:Any]=[kSecValueData as String:data,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let result=SecItemUpdate(base as CFDictionary,attributes as CFDictionary)
        if result==errSecItemNotFound {var q=base;attributes.forEach {q[$0.key]=$0.value};guard SecItemAdd(q as CFDictionary,nil)==errSecSuccess else{throw PassChatGPTError(code:"KEYCHAIN_FAILURE")}}
        else if result != errSecSuccess {throw PassChatGPTError(code:"KEYCHAIN_FAILURE")}
    }
    static func remove() throws {for q in [query,registrationQuery,snapshotQuery] {let result=SecItemDelete(q as CFDictionary);guard result==errSecSuccess || result==errSecItemNotFound else{throw PassChatGPTError(code:"KEYCHAIN_FAILURE")}}}
}

/// Single mobile account. Tokens never enter the vault, bridge, chat history or diagnostics.
@MainActor final class PassSIWCAccount: ObservableObject {
    @Published private(set) var connectionStage = "NOT_CHECKED"
    @Published private(set) var connectionRevision = UUID()
    private var lastCatalogCheck: Date?
    @Published private(set) var isRestoring = false
    private var restoreJob: UUID?
    private var signInOperation: UUID?
    private var needsConsent = false
    var requiresConsent: Bool { needsConsent }
    private func publishConnection() { connectionRevision = UUID() }
    private func loadSnapshot() {
        guard let value = credential(), let saved = PassSIWCKeychain.readSnapshot(),
              saved.matches(subject: value.subject, clientID: value.clientID) else { return }
        models = saved.models; contextLimits = saved.limits; verifiedModel = saved.selected
        verifiedSubject = value.subject; lastCatalogCheck = saved.checkedAt
        needsConsent = saved.requiresConsent ?? false
        connectionStage = needsConsent ? "AUTH_EXPIRED" : "VERIFIED"
    }
    private func persistSelection(_ value: PassSIWCCredential) throws {
        guard let selected = verifiedModel, verifiedSubject == value.subject, models.contains(selected) else { return }
        try PassSIWCKeychain.saveSnapshot(.init(subject: value.subject, clientID: value.clientID, models: models, limits: contextLimits, selected: selected, checkedAt: lastCatalogCheck ?? Date.distantPast, requiresConsent: needsConsent))
    }
    func selectModel(_ model: String) {
        guard !signingIn, !needsConsent, let value = credential(), verifiedSubject == value.subject, models.contains(model), PassChatGPTStatus.validModel(model) else { return }
        let previous = verifiedModel; verifiedModel = model
        do { try persistSelection(value); publishConnection() }
        catch { verifiedModel = previous; connectionStage = "KEYCHAIN_FAILURE"; publishConnection() }
    }
    func restoreConnection(force: Bool = false) async {
        guard connected, !needsConsent, !signingIn, restoreJob == nil else { return }
        if verifiedModel == nil { loadSnapshot(); publishConnection() }
        guard !needsConsent else { return }
        if !force, let checked = lastCatalogCheck, Date().timeIntervalSince(checked) < 300,
           let value = credential(), value.expiry.timeIntervalSinceNow > 90, !forceRefresh { return }
        let id = generation, operation = UUID(); restoreJob = operation
        signingIn = true; isRestoring = true
        defer { if restoreJob == operation { restoreJob = nil; signingIn = false; isRestoring = false; publishConnection() } }
        do {
            _ = try await verifySaved(preferred: verifiedModel, probe: false, allowFallback: true)
        } catch is CancellationError { }
        catch {
            guard generation == id else { return }
            // A transient catalog/network failure does not erase credentials or the last selected model.
            connectionStage = needsConsent ? "AUTH_EXPIRED" : "RESTORE_PENDING"
        }
    }
    static let shared=PassSIWCAccount()
    static let selectionKey="kelvin.direct.chatgpt.route.v1"
    private let browser=PassSIWCBrowser()
    private let session:URLSession
    private var models:[String]=[]
    private var contextLimits: [String: Int] = [:]
    func contextTokens(for model: String) -> Int? {
        guard status().confirmedModel == model else { return nil }; return contextLimits[model]
    }
    private var verifiedModel:String?
    private var verifiedSubject:String?
    private var generation=UUID()
    private var refreshJob:Task<PassSIWCCredential,Error>?
    private var signingIn=false
    private var forceRefresh=false
    private init(){let c=URLSessionConfiguration.ephemeral;c.urlCache=nil;c.httpCookieStorage=nil;c.httpShouldSetCookies=false;c.urlCredentialStorage=nil;c.requestCachePolicy = .reloadIgnoringLocalCacheData;c.timeoutIntervalForRequest=45;c.timeoutIntervalForResource=120;session=URLSession(configuration:c,delegate:PassSIWCNoRedirect(),delegateQueue:nil)}
    private func credential() -> PassSIWCCredential? {
        guard UserDefaults.standard.string(forKey: "kelvin.identity.scope") != nil, let value=PassSIWCKeychain.read(),PassSIWCConfiguration.issuedID(value.clientID),let config=try? PassSIWCConfiguration(clientID:value.clientID,redirect:value.redirect),config.redirect.host=="127.0.0.1",PassSIWCConfiguration.hasPlanScope(value.scope) else{return nil};return value
    }
    var connected:Bool {credential() != nil}
    var hasRegistration:Bool {PassSIWCKeychain.registration() != nil || connected}
    var email:String? {credential()?.email}
    var isBrowserPresenting: Bool { browser.isPresenting }
    func cancelLogin(){browser.cancel()}
    func resetForKelvinIdentity(){ browser.cancel(); generation=UUID(); refreshJob?.cancel(); refreshJob=nil; restoreJob=nil; signInOperation=nil; isRestoring=false; signingIn=false; models=[];contextLimits=[:]; verifiedModel=nil; verifiedSubject=nil; forceRefresh=false; needsConsent=false; lastCatalogCheck=nil; connectionStage="NOT_CHECKED"; loadSnapshot(); publishConnection() }
    private func random() throws -> String {var b=[UInt8](repeating:0,count:32);let status=b.withUnsafeMutableBytes{SecRandomCopyBytes(kSecRandomDefault,$0.count,$0.baseAddress!)};guard status==errSecSuccess else{throw PassChatGPTError(code:"AUTH_RANDOM_FAILURE")};return PassSIWCConfiguration.base64URL(Data(b))}
    private func hostID()->String {let key="kelvin.direct.siwc.host.v1";if let saved=UserDefaults.standard.string(forKey:key),saved.hasPrefix("urn:uuid:"),UUID(uuidString:String(saved.dropFirst(9))) != nil{return saved};let value="urn:uuid:"+UUID().uuidString.lowercased();UserDefaults.standard.set(value,forKey:key);return value}
    private func atStage<T>(_ stage:PassSIWCDiagnostics.Stage, _ work:() async throws -> T) async throws -> T {
        connectionStage = stage.rawValue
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
            guard result.token_type.lowercased()=="bearer",!result.access_token.isEmpty,result.access_token.utf8.count<=64_000,result.expires_in.isFinite,result.expires_in>0,result.expires_in<=31_536_000 else{throw PassChatGPTError(code:"INVALID_TOKEN")};return result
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
        guard claims["iss"] as? String==PassSIWCConfiguration.issuer,audiences.contains(config.clientID),audiences.count==1 || claims["azp"] as? String==config.clientID,claims["nonce"] as? String==nonce,let exp=claims["exp"] as? Double,exp.isFinite,exp>now-5,let iat=claims["iat"] as? Double,iat.isFinite,iat<=now+5,let sub=claims["sub"] as? String,!sub.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        if let nbf=claims["nbf"] as? Double,nbf>now+5 {throw PassChatGPTError(code:"INVALID_ID_TOKEN")}
        return (sub,claims["email"] as? String)
    }
    func signIn(preferredWindow: UIWindow? = nil) async throws -> String {
        guard !signingIn,refreshJob==nil else{throw PassChatGPTError(code:"STATE_BUSY")};signingIn=true;let operation=UUID();signInOperation=operation;defer{if signInOperation==operation {signingIn=false;signInOperation=nil;publishConnection()}}
        let identityGeneration=generation;let old=credential(),state=try random(),nonce=try random(),verifier=try random()
        let challenge=PassSIWCConfiguration.base64URL(Data(SHA256.hash(data:Data(verifier.utf8))))
        let (callback,pending)=try await atStage(.browser) { try await browser.open(clientID:old?.clientID ?? PassSIWCKeychain.registration() ?? PassSIWCConfiguration.dynamicClient,state:state,nonce:nonce,challenge:challenge,hostID:hostID(),idTokenHint:old?.idToken,preferredWindow:preferredWindow) }
        try Task.checkCancellation()
        guard generation==identityGeneration else { throw PassChatGPTError(code:"AUTH_EXPIRED") };let registration=try await atStage(.registration) { try pending.registration(from:callback,state:state) }
        let config=try PassSIWCConfiguration(clientID:registration.clientID,redirect:pending.redirect.absoluteString)
        guard generation==identityGeneration else { throw PassChatGPTError(code:"AUTH_EXPIRED") };try await atStage(.keychain) { try PassSIWCKeychain.saveRegistration(config.clientID) }
        let tokens=try await exchange(["grant_type":"authorization_code","client_id":config.clientID,"redirect_uri":config.redirect.absoluteString,"code_verifier":verifier,"code":registration.code,"resource":PassSIWCConfiguration.resource])
        guard let scope=tokens.scope,PassSIWCConfiguration.hasPlanScope(scope),let refresh=tokens.refresh_token,!refresh.isEmpty,let idToken=tokens.id_token else{throw PassChatGPTError(code:"PLAN_ACCESS_DENIED",diagnostic:"TOKEN_EXCHANGE · MISSING_REQUIRED_GRANT")}
        let (subject,email)=try await atStage(.identity) {try await verifyIdentity(idToken,config:config,nonce:nonce)};try Task.checkCancellation()
        guard generation==identityGeneration else { throw PassChatGPTError(code:"AUTH_EXPIRED") };guard old==nil || old?.subject==subject else{throw PassChatGPTError(code:"ACCOUNT_MISMATCH")}
        let value=PassSIWCCredential(clientID:config.clientID,redirect:config.redirect.absoluteString,subject:subject,email:email,idToken:idToken,access:tokens.access_token,refresh:refresh,scope:scope,expiry:Date().addingTimeInterval(tokens.expires_in))
        // Persist validated credentials before network-dependent model discovery.
        try await atStage(.keychain) { try PassSIWCKeychain.save(value) };generation=UUID();verifiedModel=nil;verifiedSubject=nil;models=[];contextLimits=[:];forceRefresh=false;needsConsent=false;lastCatalogCheck=nil;UserDefaults.standard.set("direct",forKey:Self.selectionKey)
        loadSnapshot(); needsConsent=false; publishConnection()
        return try await verifySaved(preferred:verifiedModel, allowFallback:true)
    }

    private func fresh() async throws -> PassSIWCCredential {
        guard !needsConsent, let old=credential() else{throw PassChatGPTError(code:"AUTH_EXPIRED")};if !forceRefresh && old.expiry.timeIntervalSinceNow>90{return old}
        if let job=refreshJob{return try await job.value}
        let id=generation
        let job=Task { @MainActor () throws -> PassSIWCCredential in
            let t: PassSIWCTokens
            do { t = try await self.exchange(["grant_type":"refresh_token","client_id":old.clientID,"refresh_token":old.refresh,"resource":PassSIWCConfiguration.resource]) }
            catch let error as PassChatGPTError where error.code == "AUTH_EXPIRED" {
                if self.generation == id { self.needsConsent = true; try? self.persistSelection(old); self.connectionStage = "AUTH_EXPIRED"; self.publishConnection() }
                throw error
            }
            let scope=t.scope ?? old.scope;guard PassSIWCConfiguration.hasPlanScope(scope),self.generation==id else{throw PassChatGPTError(code:"AUTH_EXPIRED")}
            let value=PassSIWCCredential(clientID:old.clientID,redirect:old.redirect,subject:old.subject,email:old.email,idToken:old.idToken,access:t.access_token,refresh:t.refresh_token ?? old.refresh,scope:scope,expiry:Date().addingTimeInterval(t.expires_in))
            guard !value.refresh.isEmpty else{throw PassChatGPTError(code:"INVALID_TOKEN")};try PassSIWCKeychain.save(value);self.forceRefresh=false;return value
        };refreshJob=job;defer{if generation==id{refreshJob=nil}};return try await job.value
    }
    private func catalog(_ value:PassSIWCCredential) async throws -> (models: [String], limits: [String: Int]) {
        try await atStage(.catalog) {
            var req=URLRequest(url:URL(string:"https://api.openai.com/v1/models")!)
            req.setValue("Bearer "+value.access,forHTTPHeaderField:"Authorization")
            req.setValue("application/json",forHTTPHeaderField:"Accept")
            let data = try await checkedData(req,stage:.catalog,limit:2_000_000)
            let available=try PassSIWCConfiguration.models(data)
            guard !available.isEmpty else{throw PassChatGPTError(code:"MODEL_UNAVAILABLE",diagnostic:"MODEL_CATALOG · HTTP 200 · NO_DISPLAYABLE_MODELS")}
            return (available, PassSIWCConfiguration.contextLimits(data, eligible: available))
        }
    }
    private func response(_ prompt:String,model:String,value:PassSIWCCredential,webSearch:Bool=false,onEvent:(@Sendable (PassResponseEvent)->Void)?=nil) async throws -> String {
        let id = generation
        let request=try PassSIWCInferenceTransport.request(prompt:prompt,model:model,access:value.access,webSearch:webSearch)
        do {return try await PassSIWCInferenceTransport.execute(request,onEvent:onEvent)}
        catch let error as PassChatGPTError {
            if error.code=="AUTH_EXPIRED", id == generation, credential()?.subject == value.subject {forceRefresh=true;publishConnection()}
            throw error
        }
    }
    func verify(preferred:String?=nil) async throws -> String {
        guard !signingIn else{throw PassChatGPTError(code:"STATE_BUSY")}
        signingIn=true;let operation=UUID();signInOperation=operation;defer{if signInOperation==operation {signingIn=false;signInOperation=nil;publishConnection()}}
        return try await verifySaved(preferred:preferred)
    }
    private func verifySaved(preferred:String?, probe:Bool = true, allowFallback:Bool = false) async throws -> String {
        let id=generation
        var value=try await fresh();let catalogResult:(models: [String], limits: [String: Int])
        do {catalogResult=try await catalog(value)} catch let e as PassChatGPTError where e.code=="AUTH_EXPIRED" {
            guard id == generation else {throw PassChatGPTError(code:"AUTH_EXPIRED")}
            forceRefresh=true;value=try await fresh();catalogResult=try await catalog(value)
        }
        let available = catalogResult.models
        try Task.checkCancellation(); guard id == generation else { throw PassChatGPTError(code:"AUTH_EXPIRED") }
        if let preferred, !available.contains(preferred), !allowFallback { throw PassChatGPTError(code:"MODEL_UNAVAILABLE", diagnostic:"MODEL_CATALOG · SELECTED_MODEL_UNAVAILABLE") }
        guard let model=preferred.flatMap({ available.contains($0) ? $0 : nil }) ?? available.first else{throw PassChatGPTError(code:"MODEL_UNAVAILABLE")}
        if probe { _=try await atStage(.inference) {try await response("Reply with exactly OK.",model:model,value:value)} }
        try Task.checkCancellation();guard id==generation,credential()?.subject==value.subject else{throw PassChatGPTError(code:"AUTH_EXPIRED")}
        models=available;contextLimits=catalogResult.limits;verifiedModel=model;verifiedSubject=value.subject;lastCatalogCheck=Date();needsConsent=false
        try persistSelection(value);connectionStage="VERIFIED";publishConnection();return model
    }
    func status() -> PassChatGPTStatus {
        guard let c=credential() else{return .init(state:"disconnected",code:"DISCONNECTED",models:[])}
        if needsConsent {return .init(state:"unknown",code:"AUTH_EXPIRED",models:[])}
        // The saved selection is ready for use; token freshness is enforced immediately before each request.
        if let model=verifiedModel,verifiedSubject==c.subject {return .init(state:"connected",code:"VERIFIED",models:models,model:model)}
        return .init(state:"unknown",code:"TEST_REQUIRED",models:models)
    }
    func ask(model:String,prompt:String,operation:UUID,webSearch:Bool=false,onEvent:(@Sendable (PassResponseEvent)->Void)?=nil,quickPermit:KelvinQuickPermit?=nil) async throws -> PassChatGPTStatus {
        let id=generation;let value=try await fresh();guard generation==id,verifiedModel==model,verifiedSubject==value.subject,models.contains(model) else{throw PassChatGPTError(code:"MODEL_UNAVAILABLE")}
        try Task.checkCancellation()
        guard let owner = UserDefaults.standard.string(forKey: "kelvin.identity.scope"),
              !UserDefaults.standard.bool(forKey: "kelvin.vault.offline." + owner),
              UIApplication.shared.isProtectedDataAvailable else { throw PassChatGPTError(code: "AUTH_EXPIRED") }
        if let quickPermit { try quickPermit.checkProvider(owner: owner) }
        else { guard UIApplication.shared.applicationState == .active else { throw PassChatGPTError(code: "AUTH_EXPIRED") } }
        let reply=try await atStage(.inference) {try await response(prompt,model:model,value:value,webSearch:webSearch,onEvent:onEvent)};try Task.checkCancellation();guard generation==id else{throw PassChatGPTError(code:"AUTH_EXPIRED")}
        return .init(state:"connected",code:"VERIFIED",models:models,model:model,operation:operation.uuidString.lowercased(),reply:reply)
    }
    func signOut() async throws {
        guard !signingIn else{throw PassChatGPTError(code:"STATE_BUSY")};signingIn=true;let operation=UUID();signInOperation=operation;defer{if signInOperation==operation {signingIn=false;signInOperation=nil;publishConnection()}};let id=generation;let pending=refreshJob; if let pending {_ = try? await pending.value}
        guard id==generation else {throw PassChatGPTError(code:"AUTH_EXPIRED")}
        let old=credential();let registered=hasRegistration;generation=UUID();refreshJob=nil;verifiedModel=nil;verifiedSubject=nil;models=[];contextLimits=[:];lastCatalogCheck=nil;needsConsent=false;forceRefresh=false;try PassSIWCKeychain.remove();UserDefaults.standard.set("direct",forKey:Self.selectionKey);connectionStage="DISCONNECTED";publishConnection()
        guard let old else{if registered {throw PassChatGPTError(code:"REVOCATION_UNCONFIRMED")};return}
        // Discover the official revocation endpoint. Do not send a token to an arbitrary host.
        do {let data=try await checkedData(URLRequest(url:URL(string:"https://auth.openai.com/.well-known/openid-configuration")!),stage:.revocation);guard let obj=try JSONSerialization.jsonObject(with:data) as? [String:Any],obj["issuer"] as? String==PassSIWCConfiguration.issuer,let raw=obj["revocation_endpoint"] as? String,let c=URLComponents(string:raw),c.scheme=="https",c.host=="auth.openai.com",c.user==nil,c.password==nil,c.port==nil,c.query==nil,c.fragment==nil,let url=c.url else{throw PassChatGPTError(code:"REVOCATION_UNCONFIRMED")};var req=URLRequest(url:url);req.httpMethod="POST";req.setValue("application/x-www-form-urlencoded",forHTTPHeaderField:"Content-Type");req.httpBody=PassSIWCConfiguration.form(["token":old.refresh,"token_type_hint":"refresh_token","client_id":old.clientID]);_=try await checkedData(req,stage:.revocation,allowEmpty:true)} catch {throw PassChatGPTError(code:"REVOCATION_UNCONFIRMED")}
    }
}

