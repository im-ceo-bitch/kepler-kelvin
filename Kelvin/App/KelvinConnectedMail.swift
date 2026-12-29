import SwiftUI
import AuthenticationServices
import CryptoKit
import Security
import UIKit

private struct KelvinMailCredential: Codable, Identifiable, Equatable {
    let id: UUID
    let provider: KelvinMailProvider
    let subject: String
    let email: String
    let client: String
    var work: Bool
    var days: Int
    var access: String
    var refresh: String
    var scope: String
    var expires: Date
    var checked: Date
    let consentedAt: Date
    var analysis: KelvinMailAnalysis? = nil
    var analysisAt: Date? = nil
}

// Independent, device-only Keychain item. Never part of Vault, cloud snapshots or .kelvinpass.
private enum KelvinMailKeychain {
    static func query(_ owner: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.kelvin.ac.mail.v1." + owner, kSecAttrAccount as String: "connections", kSecAttrSynchronizable as String: false] }
    static func load(_ owner: String) throws -> [KelvinMailCredential] {
        var q = query(owner); q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?; let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = result as? Data else { throw KelvinMailError.storage }
        return try JSONDecoder().decode([KelvinMailCredential].self, from: data)
    }
    static func save(_ values: [KelvinMailCredential], owner: String) throws {
        let q = query(owner)
        if values.isEmpty { let status = SecItemDelete(q as CFDictionary); guard status == errSecSuccess || status == errSecItemNotFound else { throw KelvinMailError.storage }; return }
        let data = try JSONEncoder().encode(values)
        let status = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound { var item = q; item[kSecValueData as String] = data; item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly; guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw KelvinMailError.storage } }
        else if status != errSecSuccess { throw KelvinMailError.storage }
    }
}

private final class KelvinMailNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor private final class KelvinMailBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var pending: CheckedContinuation<URL, Error>?
    private var timeout: Task<Void, Never>?
    private var anchor: UIWindow?
    private var attempt: UUID?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // start() is only called after acquiring a real, visible key window.
        // Keep it alive even while the app becomes inactive during OAuth.
        anchor ?? ASPresentationAnchor()
    }
    func open(_ url: URL, scheme: String) async throws -> URL {
        try Task.checkCancellation()
        guard pending == nil else { throw KelvinMailError.denied }
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
            .filter({ $0.activationState == .foregroundActive })
            .flatMap(\.windows).first(where: { $0.isKeyWindow && !$0.isHidden && $0.rootViewController != nil }) else {
            throw KelvinMailError.presentation
        }
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                anchor = window; pending = continuation; attempt = id
                let web = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { [weak self] url, error in
                    let result: Result<URL, Error>
                    if let url { result = .success(url) }
                    else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin { result = .failure(KelvinMailError.cancelled) }
                    else { result = .failure(KelvinMailError.presentation) }
                    Task { @MainActor [weak self] in self?.finish(id, result) }
                }
                session = web; web.presentationContextProvider = self; web.prefersEphemeralWebBrowserSession = false // Reuse the provider’s own sign-in session, not Kelvin cookies.
                guard web.canStart, web.start() else { finish(id, .failure(KelvinMailError.presentation), cancelWeb: true); return }
                timeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    self?.finish(id, .failure(KelvinMailError.timeout), cancelWeb: true)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish(id, .failure(CancellationError()), cancelWeb: true) }
        }
    }
    private func finish(_ id: UUID, _ result: Result<URL, Error>, cancelWeb: Bool = false) {
        guard attempt == id, let continuation = pending else { return }
        let web = session
        pending = nil; session = nil; attempt = nil; anchor = nil; timeout?.cancel(); timeout = nil
        if cancelWeb { web?.cancel() }
        continuation.resume(with: result)
    }
    func cancel() { if let attempt { finish(attempt, .failure(KelvinMailError.cancelled), cancelWeb: true) } }
}

@MainActor private final class KelvinMailModel: ObservableObject {
    @Published private(set) var accounts: [KelvinMailCredential] = []
    @Published private(set) var busy = false
    @Published private(set) var loaded = false
    @Published var message: String?
    @Published private(set) var progress: String?
    @Published private(set) var awaitingProvider = false
    @Published private(set) var analyses: [UUID: KelvinMailAnalysis] = [:]
    @Published private(set) var accountErrors: [UUID: String] = [:]
    @Published private(set) var scanErrors: [UUID: String] = [:]
    @Published private(set) var summaries: [UUID: MailboxSummary] = [:]
    struct MailboxSummary {
        let total: Int
        let unread: Int?
        let inboxOnly: Bool
    }
    private var operation: Task<Void, Never>?
    private let owner: String
    private let kelvinSession: KelvinSession
    private let browser = KelvinMailBrowser()
    private var generation = UUID()
    private let network: URLSession = {
        let c = URLSessionConfiguration.ephemeral; c.httpCookieStorage = nil; c.httpShouldSetCookies = false; c.urlCache = nil; c.requestCachePolicy = .reloadIgnoringLocalCacheData; c.timeoutIntervalForRequest = 30; c.timeoutIntervalForResource = 60; c.urlCredentialStorage = nil
        return URLSession(configuration: c, delegate: KelvinMailNoRedirect(), delegateQueue: nil)
    }()
    init(session: KelvinSession) { self.kelvinSession = session; self.owner = session.account.id }
    private func ensure(_ epoch: UUID) throws {
        guard epoch == generation, !Task.isCancelled, UIApplication.shared.isProtectedDataAvailable, KelvinSessionStore.read() == kelvinSession else { throw KelvinMailError.cancelled }
    }
    func load() {
        do { try ensure(generation); let stored = try KelvinMailKeychain.load(owner); guard Set(stored.map(\.id)).count == stored.count else { throw KelvinMailError.storage }; accounts = stored; analyses = Dictionary(uniqueKeysWithValues: accounts.compactMap { value in value.analysis.map { (value.id, $0) } }); loaded = true; message = nil }
        catch { accounts = []; loaded = false; message = KelvinMailError.storage.rawValue }
    }
    func cancelOperation() {
        generation = UUID(); operation?.cancel(); operation = nil; browser.cancel(); busy = false; awaitingProvider = false; progress = nil
        message = KelvinMailError.cancelled.rawValue
    }
    func close() { cancelOperation(); accounts = []; summaries = [:]; analyses = [:]; accountErrors = [:]; scanErrors = [:]; loaded = false; message = nil }
    func startConnect(_ provider: KelvinMailProvider, email: KelvinMailAddress, work: Bool, days: Int, replacing: UUID? = nil, authorizeReturn: @escaping @MainActor () async throws -> Void) {
        guard loaded, !busy, operation == nil, Self.configuredServices.contains(provider) else { return }
        let epoch = generation; busy = true; message = nil; progress = "Opening provider sign-in"
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.connect(provider, email: email, work: work, days: days, replacing: replacing, epoch: epoch, authorizeReturn: authorizeReturn)
        }
    }
    func startVerify(_ id: UUID) {
        guard loaded, !busy, operation == nil,
              accounts.contains(where: { $0.id == id && Self.configuredServices.contains($0.provider) }) else { return }
        let epoch = generation; busy = true; message = nil; progress = "Verifying mail access"; summaries[id] = nil
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.verify(id, epoch: epoch)
            self.finishOperation(epoch)
        }
    }

    func startRefreshAll(onlyStale: Bool = false) {
        guard loaded, !busy, operation == nil, !accounts.isEmpty else { return }
        let now = Date(), epoch = generation
        let ids = accounts.filter { account in
            guard Self.configuredServices.contains(account.provider) else { return false }
            return !onlyStale || now.timeIntervalSince(account.analysisAt ?? .distantPast) > 900 || account.expires <= now
        }.map(\.id)
        guard !ids.isEmpty else { return }
        busy = true; message = nil; progress = "Verifying mail access"
        operation = Task { @MainActor [weak self] in
            guard let self else { return }
            for id in ids { guard epoch == self.generation, !Task.isCancelled else { break }; await self.verify(id, epoch: epoch) }
            self.finishOperation(epoch)
        }
    }
    private func finishOperation(_ epoch: UUID) {
        if epoch == generation { busy = false; awaitingProvider = false; progress = nil; operation = nil }
    }
    // Only the domain is sent to the fixed DNS resolver, never the full email or tokens.
    func discover(_ address: KelvinMailAddress) async -> KelvinMailProvider? {
        if let provider = address.provider { return provider }
        guard !address.unsupportedConsumer else { return nil }
        var parts = URLComponents(string: "https://dns.google/resolve")!
        parts.queryItems = [.init(name: "name", value: address.domain), .init(name: "type", value: "MX")]
        guard let url = parts.url else { return nil }
        var request = URLRequest(url: url); request.timeoutInterval = 8
        struct DNS: Decodable { struct Record: Decodable { let type: Int; let data: String }; let Answer: [Record]? }
        guard let result = try? JSONDecoder().decode(DNS.self, from: await data(request)) else { return nil }
        return KelvinMailAddress.provider(mxHosts: (result.Answer ?? []).filter { $0.type == 15 }.compactMap { $0.data.split(separator: " ").last.map(String.init) })
    }

    // A saved account can outlive its provider configuration. Keep local access
    // and disconnect available, but never attempt a refresh for such an account.
    static let configuredServices = KelvinMailProvider.allCases.filter {
        (try? KelvinMailModel.configuration($0)) != nil
    }
    static func configuration(_ provider: KelvinMailProvider) throws -> KelvinMailOAuth {
        let bundle = Bundle.main
        let key = provider.google ? "KelvinMailGoogleClientID" : "KelvinMailMicrosoftClientID"
        let client = bundle.object(forInfoDictionaryKey: key) as? String ?? ""
        let types = bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        return try KelvinMailOAuth(provider: provider, client: client, registeredSchemes: types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] })
    }
    private func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw KelvinMailError.denied }
        return Self.base64(Data(bytes))
    }
    private static func base64(_ data: Data) -> String { data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    private struct Tokens: Decodable { let access_token: String; let refresh_token: String?; let expires_in: Double; let scope: String?; let token_type: String }
    private struct Profile: Decodable { let emailAddress: String?; let id: String?; let mail: String?; let userPrincipalName: String?; let messagesTotal: Int? }
    private func data(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await KelvinBoundedHTTP.read(network, request: request, limit: 256_000)
        guard let http = response as? HTTPURLResponse else { throw KelvinMailError.response }
        guard data.count <= 256_000 else { throw KelvinMailError.response }
        if http.statusCode == 401 { throw KelvinMailError.expired }
        if http.statusCode == 403 { throw KelvinMailError.providerAccess }
        if http.statusCode == 429 { throw KelvinMailError.rateLimited }
        if http.statusCode == 400, request.httpMethod == "POST", let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            switch payload["error"] as? String {
            case "invalid_grant": throw KelvinMailError.expired
            case "invalid_client", "unauthorized_client", "redirect_uri_mismatch": throw KelvinMailError.configuration
            case "access_denied", "invalid_scope": throw KelvinMailError.providerAccess
            default: break
            }
        }
        guard (200..<300).contains(http.statusCode) else { throw KelvinMailError.network }; return data
    }
    private func tokens(_ config: KelvinMailOAuth, fields: [String: String], previousScope: String? = nil) async throws -> (Tokens, String) {
        var request = URLRequest(url: config.provider.token); request.httpMethod = "POST"; request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = fields; form["client_id"] = config.client; request.httpBody = KelvinMailOAuth.form(form)
        let token = try JSONDecoder().decode(Tokens.self, from: await data(request))
        guard token.token_type.lowercased() == "bearer", !token.access_token.isEmpty, token.expires_in.isFinite, token.expires_in > 0, token.expires_in <= 86400, let scope = token.scope ?? previousScope, config.allows(scope) else { throw KelvinMailError.denied }; return (token, scope)
    }
    private func profile(_ config: KelvinMailOAuth, access: String) async throws -> (String, String, MailboxSummary?) {
        var request = URLRequest(url: config.provider.profile); request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        let value = try JSONDecoder().decode(Profile.self, from: await data(request))
        guard let email = config.provider.google ? value.emailAddress : (value.mail ?? value.userPrincipalName), email.contains("@"), email.count <= 320 else { throw KelvinMailError.response }
        guard let subject = config.provider.google ? email.lowercased() : value.id, !subject.isEmpty else { throw KelvinMailError.response }
        if !config.provider.google {
            var inbox = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me/mailFolders/inbox?$select=id,totalItemCount,unreadItemCount")!); inbox.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
            struct Folder: Decodable { let id: String; let totalItemCount: Int?; let unreadItemCount: Int? }
            let folder = try JSONDecoder().decode(Folder.self, from: await data(inbox)); guard !folder.id.isEmpty else { throw KelvinMailError.response }
            let summary = folder.totalItemCount.map { MailboxSummary(total: $0, unread: folder.unreadItemCount, inboxOnly: true) }
            return (subject, email, summary)
        }
        return (subject, email, value.messagesTotal.map { MailboxSummary(total: $0, unread: nil, inboxOnly: false) })
    }
    private func commit(_ values: [KelvinMailCredential], _ epoch: UUID) throws { try ensure(epoch); guard try KelvinMailKeychain.load(owner) == accounts else { load(); throw KelvinMailError.storage }; try KelvinMailKeychain.save(values, owner: owner); accounts = values }
    private func fail(_ error: Error, epoch: UUID) {
        guard epoch == generation else { return }
        if error is CancellationError { message = KelvinMailError.cancelled.rawValue }
        else if let error = error as? URLError, error.code == .timedOut { message = KelvinMailError.timeout.rawValue }
        else { message = (error as? KelvinMailError ?? .network).rawValue }
    }
    private func connect(_ provider: KelvinMailProvider, email requested: KelvinMailAddress, work: Bool, days: Int, replacing: UUID?, epoch: UUID, authorizeReturn: @MainActor () async throws -> Void) async {
        defer { finishOperation(epoch) }
        do {
            try ensure(epoch); let config = try Self.configuration(provider), verifier = try random(), state = try random()
            let challenge = Self.base64(Data(SHA256.hash(data: Data(verifier.utf8))))
            progress = "Opening provider sign-in"
            awaitingProvider = true
            guard let scheme = config.redirect.scheme else { throw KelvinMailError.configuration }
            let callback = try await browser.open(config.authorization(state: state, challenge: challenge, email: requested.value), scheme: scheme)
            // Google/Microsoft can ask the user to approve a push in a different app.
            // Wait for the active scene; reauthorize the local vault before exchanging the code.
            let deadline = ContinuousClock().now.advanced(by: .seconds(20))
            while UIApplication.shared.applicationState != .active {
                guard epoch == generation, ContinuousClock().now < deadline else { throw KelvinMailError.timeout }
                try await Task.sleep(for: .milliseconds(150))
            }
            try ensure(epoch); try await authorizeReturn(); try ensure(epoch)
            awaitingProvider = false
            let code = try config.code(from: callback, state: state)
            progress = "Verifying mail access"
            let (token, scope) = try await tokens(config, fields: ["grant_type": "authorization_code", "code": code, "redirect_uri": config.redirect.absoluteString, "code_verifier": verifier])
            try ensure(epoch); let (subject, email, summary) = try await profile(config, access: token.access_token); try ensure(epoch)
            guard requested.matches(email) else { throw KelvinMailError.emailMismatch }
            let old = accounts.first { $0.id == replacing }
            if replacing != nil && (old?.subject != subject || old?.provider.family != provider.family) { throw KelvinMailError.mismatch }
            if accounts.contains(where: { $0.provider.family == provider.family && $0.subject == subject && $0.id != replacing }) { throw KelvinMailError.duplicate }
            guard let refresh = token.refresh_token ?? (old?.client == config.client ? old?.refresh : nil), !refresh.isEmpty else { throw KelvinMailError.denied }
            let value = KelvinMailCredential(id: old?.id ?? UUID(), provider: provider, subject: subject, email: email, client: config.client, work: work, days: days, access: token.access_token, refresh: refresh, scope: scope, expires: Date().addingTimeInterval(token.expires_in), checked: Date(), consentedAt: Date())
            try commit(accounts.filter { $0.id != value.id } + [value], epoch); analyses[value.id] = nil; scanErrors[value.id] = nil; accountErrors[value.id] = nil; summaries[value.id] = summary; message = "Connection verified"
            await analyze(value, epoch: epoch)
        } catch { fail(error, epoch: epoch) }
    }
    private func verify(_ id: UUID, epoch: UUID) async {
        guard var value = accounts.first(where: { $0.id == id }),
              Self.configuredServices.contains(value.provider) else { return }
        do {
            try ensure(epoch); accountErrors[id] = nil
            progress = "Verifying mail access"
            let config = try Self.configuration(value.provider); guard value.client == config.client else { throw KelvinMailError.expired }
            let (token, scope) = try await tokens(config, fields: ["grant_type": "refresh_token", "refresh_token": value.refresh], previousScope: value.scope)
            try ensure(epoch)
            value.access = token.access_token; value.refresh = token.refresh_token ?? value.refresh; value.expires = Date().addingTimeInterval(token.expires_in); value.scope = scope
            // Persist rotated refresh credential before the next provider request.
            try commit(accounts.map { $0.id == id ? value : $0 }, epoch)
            let (subject, email, summary) = try await profile(config, access: value.access); try ensure(epoch)
            guard subject == value.subject else { try commit(accounts.filter { $0.id != id }, epoch); summaries[id] = nil; throw KelvinMailError.mismatch }
            guard !email.isEmpty else { throw KelvinMailError.response }; value.checked = Date(); try commit(accounts.map { $0.id == id ? value : $0 }, epoch); summaries[id] = summary; message = "Connection verified"
            await analyze(value, epoch: epoch)
        } catch { if epoch == generation { accountErrors[id] = (error as? KelvinMailError ?? .network).rawValue; summaries[id] = nil; analyses[id] = nil }; fail(error, epoch: epoch) }
    }
    // The metadata scopes intentionally prohibit bodies and attachments. Gmail metadata
    // cannot use q=; filter dates on the device. Limit a scan to 50 messages / 90 seconds.
    private func analyze(_ account: KelvinMailCredential, epoch: UUID) async {
        var result = KelvinMailAnalysis()
        let now = Date(), since = now.addingTimeInterval(-Double(account.days) * 86400)
        let deadline = ContinuousClock().now.advanced(by: .seconds(90))
        progress = "Analyzing mail headers"; scanErrors[account.id] = nil
        func request(_ url: URL) async throws -> Data {
            try ensure(epoch)
            guard ContinuousClock().now < deadline else { throw KelvinMailError.timeout }
            var req = URLRequest(url: url); req.timeoutInterval = 12
            req.setValue("Bearer " + account.access, forHTTPHeaderField: "Authorization")
            return try await data(req)
        }
        func url(_ base: String, _ query: [URLQueryItem]) throws -> URL {
            guard var p = URLComponents(string: base) else { throw KelvinMailError.response }
            p.queryItems = query; guard let u = p.url else { throw KelvinMailError.response }; return u
        }
        do {
            if account.provider.google {
                struct List: Decodable { struct Ref: Decodable { let id: String }; let messages: [Ref]?; let nextPageToken: String? }
                struct Header: Decodable { let name: String; let value: String }
                struct Message: Decodable { struct Payload: Decodable { let headers: [Header]? }; let internalDate: String?; let payload: Payload? }
                var page: String?, seen = Set<String>(), seenPages = Set<String>()
                repeat {
                    if seenPages.count >= 4 { result.partial = true; break }
                    var params: [URLQueryItem] = [.init(name: "maxResults", value: "25"), .init(name: "fields", value: "messages(id),nextPageToken")]
                    if let page { params.append(.init(name: "pageToken", value: page)) }
                    let list = try JSONDecoder().decode(List.self, from: await request(try url("https://gmail.googleapis.com/gmail/v1/users/me/messages", params)))
                    for ref in list.messages ?? [] {
                        if result.inspected >= 50 { result.partial = true; break }
                        guard ref.id.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil else { throw KelvinMailError.response }
                        guard seen.insert(ref.id).inserted else { continue }
                        let query: [URLQueryItem] = [.init(name: "format", value: "metadata"), .init(name: "metadataHeaders", value: "From"), .init(name: "metadataHeaders", value: "Subject"), .init(name: "fields", value: "internalDate,payload(headers(name,value))")]
                        let message = try JSONDecoder().decode(Message.self, from: await request(try url("https://gmail.googleapis.com/gmail/v1/users/me/messages/" + ref.id, query)))
                        let headers = message.payload?.headers ?? []
                        let date = message.internalDate.flatMap(Double.init).flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0 / 1000) : nil }
                        result.inspect(sender: headers.first { $0.name.lowercased() == "from" }?.value ?? "", subject: headers.first { $0.name.lowercased() == "subject" }?.value ?? "", date: date, since: since, now: now)
                    }
                    page = list.nextPageToken
                    if let page, !seenPages.insert(page).inserted { throw KelvinMailError.response }
                } while page != nil && result.inspected < 50
                if page != nil { result.partial = true }
            } else {
                struct List: Decodable {
                    struct Message: Decodable { struct Sender: Decodable { struct Address: Decodable { let address: String? }; let emailAddress: Address? }; let id: String; let from: Sender?; let subject: String?; let receivedDateTime: String? }
                    let value: [Message]; let next: String?
                    enum CodingKeys: String, CodingKey { case value; case next = "@odata.nextLink" }
                }
                let iso = ISO8601DateFormatter(); let fractional = ISO8601DateFormatter(); fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                var next: URL? = try url("https://graph.microsoft.com/v1.0/me/messages", [.init(name: "$top", value: "25"), .init(name: "$select", value: "id,from,subject,receivedDateTime"), .init(name: "$orderby", value: "receivedDateTime desc"), .init(name: "$filter", value: "receivedDateTime ge " + iso.string(from: since))])
                var seen = Set<String>(), seenPages = Set<String>()
                while let current = next, result.inspected < 50 {
                    if seenPages.count >= 4 { result.partial = true; break }
                    guard current.scheme == "https", current.host == "graph.microsoft.com", current.port == nil, current.user == nil, current.password == nil, current.fragment == nil, current.path == "/v1.0/me/messages", seenPages.insert(current.absoluteString).inserted else { throw KelvinMailError.response }
                    let page = try JSONDecoder().decode(List.self, from: await request(current))
                    for message in page.value {
                        if result.inspected >= 50 { result.partial = true; break }
                        guard seen.insert(message.id).inserted else { continue }
                        let date = message.receivedDateTime.flatMap { iso.date(from: $0) ?? fractional.date(from: $0) }
                        result.inspect(sender: message.from?.emailAddress?.address ?? "", subject: message.subject ?? "", date: date, since: since, now: now)
                    }
                    next = try page.next.map { value in guard let u = URL(string: value) else { throw KelvinMailError.response }; return u }
                }
                if next != nil { result.partial = true }
            }
            try ensure(epoch); try saveAnalysis(result, id: account.id, epoch: epoch)
        } catch {
            guard epoch == generation, !Task.isCancelled else { return }
            result.partial = true
            if result.inspected > 0 { try? saveAnalysis(result, id: account.id, epoch: epoch); analyses[account.id] = result }
            scanErrors[account.id] = (error as? KelvinMailError ?? .network).rawValue
        }
    }
    private func saveAnalysis(_ result: KelvinMailAnalysis, id: UUID, epoch: UUID) throws {
        try ensure(epoch)
        guard accounts.contains(where: { $0.id == id }) else { throw KelvinMailError.storage }
        try commit(accounts.map { var value = $0; if value.id == id { value.analysis = result; value.analysisAt = Date() }; return value }, epoch)
        analyses[id] = result
    }
    func update(_ id: UUID, work: Bool, days: Int) {
        guard loaded, !busy else { return }; let epoch = generation
        do { try commit(accounts.map { var v = $0; if v.id == id { v.work = work; if v.days != days { v.days = days; v.analysis = nil; v.analysisAt = nil } }; return v }, epoch); analyses[id] = accounts.first { $0.id == id }?.analysis } catch { fail(error, epoch: epoch) }
    }
    func remove(_ id: UUID) {
        guard loaded, !busy else { return }; let epoch = generation
        do { try commit(accounts.filter { $0.id != id }, epoch); summaries[id] = nil; analyses[id] = nil; accountErrors[id] = nil; scanErrors[id] = nil; message = "Mail disconnected locally" } catch { fail(error, epoch: epoch) }
    }
}

@MainActor struct KelvinConnectedMailPage: View {
    @ObservedObject var state: AppState
    @StateObject private var model: KelvinMailModel
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @FocusState private var emailFocused: Bool
    @State private var pageVisible = false
    @State private var email = ""
    @State private var discovered: KelvinMailProvider?
    @State private var chooseProvider = false
    @State private var discovering = false
    @State private var discoveryTask: Task<Void, Never>?
    @State private var discoveryEpoch = UUID()
    @State private var editing: UUID?
    @State private var selected: KelvinMailProvider?
    @State private var removal: UUID?
    @State private var work = false
    @State private var days = 90
    @State private var authorized = false
    @State private var unlocking = false
    @State private var unlockGeneration = UUID()
    @State private var reconnect: KelvinMailCredential?
    @State private var candidate: KelvinMailFinding?
    @State private var candidateEmail = ""
    @State private var candidateWorkspace: UUID?
    @State private var savedCandidates: Set<String> = []
    @State private var saving = false
    @State private var saveTask: Task<Void, Never>?
    private var accent: Color { Color.accentColor }
    init(state: AppState) { self.state = state; _model = StateObject(wrappedValue: KelvinMailModel(session: state.session)) }
    private func t(_ key: String) -> String { KelvinLanguage.text(key, locale: locale) }
    private var visible: Bool { pageVisible && authorized && model.loaded && state.vaultAuthorized && !state.sessionExpired && phase == .active }
    private var blocked: Bool { model.busy || discovering || saving }
    private static let configuredServices = KelvinMailModel.configuredServices
    private var serviceNames: String {
        Self.configuredServices.map(\.title).joined(separator: " · ")
    }
    private var canRefresh: Bool {
        model.accounts.contains { Self.configuredServices.contains($0.provider) }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: KelvinDesign.Layout.sectionGap) {
                hero
                operationStatus
                if visible {
                    if !model.accounts.isEmpty { accountsSection }
                    connectSection
                    if !model.analyses.isEmpty || !model.scanErrors.isEmpty { intelligenceSection }
                } else if phase == .active && !model.awaitingProvider && !model.busy && !unlocking {
                    Button { Task { await unlock() } } label: { Label(t("Unlock"), systemImage: "lock.open") }.buttonStyle(KelvinCapsuleAction())
                }
            }.padding(KelvinDesign.pageInset).frame(maxWidth: 620).frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(KelvinDesign.dashboardBackground.ignoresSafeArea()).kelvinSettingsPage("Connected Mail").privacySensitive().tint(accent)
        .onAppear { pageVisible = true }
        .task { await unlock() }
        .onDisappear { pageVisible = false; closePage() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in closePage() }
        .onChange(of: phase) { _, new in
            if new == .background {
                if model.awaitingProvider { authorized = false; selected = nil; candidate = nil }
                else { closePage() }
            }
            if new == .active && !authorized && !model.busy { Task { await unlock() } }
        }
        .onChange(of: model.busy) { _, busy in if !busy && phase == .active && !authorized { Task { await unlock(refresh: false) } } }
        .onChange(of: state.vaultAuthorized) { _, allowed in
            if !allowed { if model.awaitingProvider { authorized = false } else { closePage() } }
        }
        .onChange(of: state.sessionExpired) { _, expired in if expired { closePage() } }
        .sheet(item: $selected, onDismiss: {
            if let value = reconnect, let address = KelvinMailAddress(value.email) {
                reconnect = nil; begin(value.provider, address: address, work: value.work, days: value.days, replacing: value.id)
            }
        }) { provider in configurationSheet(provider) }
        .confirmationDialog(t("Disconnect mail?"), isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })) {
            Button(t("Disconnect"), role: .destructive) { if let id = removal { model.remove(id) }; removal = nil }
            Button(t("Cancel"), role: .cancel) { removal = nil }
        } message: { Text(t("Remove provider access separately")) }
        .confirmationDialog(t("Save account clue?"), isPresented: Binding(get: { candidate != nil }, set: { if !$0 { candidate = nil } })) {
            Button(t("Save")) { saveCandidate() }
            Button(t("Cancel"), role: .cancel) { candidate = nil }
        } message: {
            Text(candidateConfirmationMessage)
        }
    }
    private var candidateConfirmationMessage: String {
        let lead: String = t("Save a secure note, not a verified login or password.")
        let domain: String = candidate?.domain ?? ""
        let workspaceName: String = state.workspaces.first(where: { $0.id == candidateWorkspace })?.name ?? ""
        let tail: String = t("Existing Vault sync settings apply.")
        return [lead, "\(domain) · \(workspaceName)", tail].joined(separator: "\n")
    }
    private var hero: some View {
        Label(t("On-device processing"), systemImage: "lock.shield")
            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var connectSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("Connect mail")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if Self.configuredServices.isEmpty {
                Label(t("Mail provider is not supported yet"), systemImage: "info.circle")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text(verbatim: serviceNames)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                emailInput
                serviceSelection
                VStack(alignment: .leading, spacing: 5) {
                    Label(t("Read-only access"), systemImage: "lock.shield").font(.footnote.weight(.medium))
                    Text(t("Mail metadata only") + " · " + t("No mail sent or deleted") + " · " + t("No external AI access"))
                    Text(t("Your provider may ask you to confirm sign-in."))
                    if let address = KelvinMailAddress(email), address.provider == nil, !address.unsupportedConsumer,
                       !chooseProvider, discovered == nil {
                        Text(t("Only the domain is checked using Google DNS."))
                    }
                }
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: email) { _, _ in
            discovered = nil
            chooseProvider = false
            if !model.busy && !discovering { model.message = nil }
        }
    }

    private var emailInput: some View {
        HStack(spacing: 6) {
            TextField(t("Enter your email address"), text: $email, prompt: Text(verbatim: "name@example.com"))
                .keyboardType(.emailAddress).textContentType(.emailAddress)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($emailFocused).submitLabel(.continue)
                .onSubmit { startDiscovery() }
                .accessibilityLabel(t("Enter your email address"))
                .accessibilityIdentifier("kelvin.mail.email")
            if !email.isEmpty {
                Button { email = ""; emailFocused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(minWidth: KelvinDesign.target, minHeight: KelvinDesign.target)
                        .contentShape(Rectangle())
                }.accessibilityLabel(t("Clear"))
            }
        }
        .padding(.leading, KelvinDesign.Layout.gutter).padding(.trailing, 6).padding(.vertical, 4)
        .frame(minHeight: KelvinDesign.Layout.rowHeight)
        .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: KelvinDesign.smallRadius))
        .disabled(blocked)
    }

    @ViewBuilder private var serviceSelection: some View {
        let address = KelvinMailAddress(email)
        let route = address?.provider ?? discovered
        if address?.unsupportedConsumer == true {
            unavailableProvider
        } else if chooseProvider, let address {
            Text(t("Choose your mail service")).font(.subheadline.weight(.medium))
            VStack(spacing: 0) {
                ForEach(Self.configuredServices) { provider in
                    Button { begin(provider, address: address, work: provider.work, days: 90) } label: {
                        HStack {
                            providerIcon(provider)
                            Text(verbatim: provider.title)
                            Spacer()
                            Image(systemName: "chevron.forward").foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        .frame(minHeight: KelvinDesign.target).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(blocked)
                }
            }
        } else {
            if let provider = discovered, address?.provider == nil {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: provider.title).font(.subheadline.weight(.semibold))
                    Button(t("Change provider")) { chooseProvider = true }
                        .font(.subheadline).frame(minHeight: KelvinDesign.target).disabled(blocked)
                }
            }
            if let route, !Self.configuredServices.contains(route) {
                unavailableProvider
            } else {
                Button { startDiscovery() } label: { Text(t("Continue")) }
                    .buttonStyle(KelvinCapsuleAction()).disabled(address == nil || blocked)
            }
        }
    }

    private var unavailableProvider: some View {
        Label(t("Mail provider is not supported yet"), systemImage: "info.circle")
            .font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("kelvin.mail.unsupported")
    }

    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(t("Mailbox overview")).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if canRefresh {
                    Button { model.startRefreshAll() } label: {
                        Image(systemName: "arrow.clockwise").font(.title3.weight(.medium))
                            .frame(minWidth: KelvinDesign.target, minHeight: KelvinDesign.target)
                            .contentShape(Rectangle())
                    }.disabled(blocked).accessibilityLabel(t("Refresh all mail"))
                }
            }
            ForEach([true, false], id: \.self) { isWork in
                let group = model.accounts.filter { $0.work == isWork }
                if !group.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(t(isWork ? "Work" : "Personal")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.bottom, 8)
                        ForEach(group) { account in
                            Button { editing = account.id; work = account.work; days = account.days; selected = account.provider } label: {
                                HStack(spacing: 12) {
                                    providerIcon(account.provider)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(account.email).font(.headline).lineLimit(2)
                                        Text(account.provider.title).font(.caption).foregroundStyle(.secondary)
                                        if !Self.configuredServices.contains(account.provider) {
                                            Text(t("Mail provider is not supported yet")).font(.caption).foregroundStyle(.secondary)
                                        } else if let error = model.accountErrors[account.id] { Text(t(error)).font(.caption).foregroundStyle(.orange) }
                                        else if model.summaries[account.id] != nil { Label(t("Connection verified"), systemImage: "checkmark.circle").font(.caption).foregroundStyle(accent) }
                                        else { Text(t("Last verified") + ": " + KelvinLanguage.displayDate(account.checked, locale: locale)).font(.caption).foregroundStyle(.secondary) }
                                    }; Spacer(); Image(systemName: "chevron.forward").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                                }.padding(.vertical, 12).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(blocked)
                            if account.id != group.last?.id { Divider() }
                        }
                    }.padding(18).modifier(KelvinWalletCardSurface())
                }
            }
        }
    }
    private var intelligenceSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(t("Mail insights")).font(.title2.bold())
            Text(t("Possible matches from message headers, not verified accounts.")).font(.footnote).foregroundStyle(.secondary)
            ForEach(model.accounts) { account in
                if let result = model.analyses[account.id] {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(account.email).font(.headline).lineLimit(2)
                        if let summary = model.summaries[account.id] { Text(t(summary.inboxOnly ? "Inbox messages" : "Mailbox messages") + ": " + KelvinLanguage.displayNumber(summary.total, locale: locale)).font(.subheadline).foregroundStyle(.secondary) }
                        let headersLabel: String = t("Headers checked")
                        let inspected: String = KelvinLanguage.displayNumber(result.inspected, locale: locale)
                        let periodLabel: String = t("Analysis period")
                        let period: String = KelvinLanguage.displayNumber(account.days, locale: locale)
                        let analysisSummary: String = "\(headersLabel): \(inspected) · \(periodLabel): \(period)"
                        Text(analysisSummary).font(.caption).foregroundStyle(.secondary)
                        if let date = account.analysisAt { Text(t("Last analysis") + ": " + KelvinLanguage.displayDate(date, locale: locale)).font(.caption).foregroundStyle(.secondary) }
                        if result.partial { Label(t("Partial scan — more mail may be available"), systemImage: "info.circle").font(.caption).foregroundStyle(.secondary) }
                        if let error = model.scanErrors[account.id] { Text(t(error)).font(.caption).foregroundStyle(.orange) }
                        if result.findings.isEmpty { Text(t("No matching clues in scanned mail")).font(.subheadline).foregroundStyle(.secondary) }
                        ForEach(KelvinMailFindingKind.allCases, id: \.self) { kind in
                            let findings = result.findings.filter { $0.kind == kind }.sorted { $0.count == $1.count ? $0.domain < $1.domain : $0.count > $1.count }
                            if !findings.isEmpty {
                                Divider(); Text(t(kind.rawValue)).font(.subheadline.bold())
                                ForEach(findings) { finding in
                                    HStack(alignment: .top) {
                                        VStack(alignment: .leading, spacing: 4) { Text(finding.domain).font(.subheadline.weight(.medium)); Text(t("Matching messages") + ": " + KelvinLanguage.displayNumber(finding.count, locale: locale)).font(.caption).foregroundStyle(.secondary) }
                                        Spacer()
                                        if kind == .account, state.workspace != nil {
                                            let key = account.email + ":" + finding.id
                                            Button { candidateEmail = account.email; candidateWorkspace = state.workspace; candidate = finding } label: { Image(systemName: savedCandidates.contains(key) ? "checkmark.circle.fill" : "plus.circle").font(.title2).foregroundStyle(accent).frame(minWidth: KelvinDesign.target, minHeight: KelvinDesign.target).contentShape(Rectangle()) }.disabled(blocked || savedCandidates.contains(key)).accessibilityLabel(t("Save account clue?"))
                                        }
                                    }
                                }
                            }
                        }
                    }.padding(20).frame(maxWidth: .infinity, alignment: .leading).modifier(KelvinWalletCardSurface())
                } else if let error = model.scanErrors[account.id] {
                    VStack(alignment: .leading, spacing: 8) { Text(account.email).font(.headline); Text(t(error)).font(.footnote).foregroundStyle(.orange); if Self.configuredServices.contains(account.provider) { Button(t("Refresh")) { model.startVerify(account.id) }.disabled(blocked) } }.padding(20).frame(maxWidth: .infinity, alignment: .leading).modifier(KelvinWalletCardSurface())
                }
            }
        }
    }
    @ViewBuilder private var operationStatus: some View {
        if blocked || unlocking {
            VStack(spacing: 10) {
                ProgressView()
                if saving { Text(t("Save")).font(.footnote).foregroundStyle(.secondary) }
                else if unlocking { Text(t("Unlock")).font(.footnote).foregroundStyle(.secondary) }
                else { Text(t(discovering ? "Detecting mail provider" : (model.progress ?? "Verifying mail access"))).font(.footnote).foregroundStyle(.secondary) }
                if !saving && !unlocking { Button(t("Cancel")) { cancelDiscovery(); model.cancelOperation() }.font(KelvinDesign.TypeScale.action).frame(minHeight: KelvinDesign.target) }
            }.frame(maxWidth: .infinity).padding(12)
        }
        if let message = model.message { Text(t(message)).font(.footnote).foregroundStyle(.secondary).accessibilityAddTraits(.updatesFrequently) }
    }
    private func startDiscovery() {
        guard visible, !blocked, let address = KelvinMailAddress(email) else { return }
        emailFocused = false; model.message = nil; chooseProvider = false
        guard !address.unsupportedConsumer, !Self.configuredServices.isEmpty else { return }
        if let provider = address.provider ?? discovered {
            guard Self.configuredServices.contains(provider) else { return }
            begin(provider, address: address, work: provider.work, days: 90)
            return
        }
        discovering = true; let epoch = UUID(); discoveryEpoch = epoch
        discoveryTask = Task { @MainActor in
            let provider = await model.discover(address)
            guard epoch == discoveryEpoch, !Task.isCancelled else { return }
            discovering = false; discoveryTask = nil
            guard visible, KelvinMailAddress(email)?.value == address.value else { return }
            // MX is a routing clue, not proof of account type. Let the user correct it.
            if let provider { discovered = provider; chooseProvider = false } else { chooseProvider = true }
        }
    }
    private func cancelDiscovery() { discoveryEpoch = UUID(); discoveryTask?.cancel(); discoveryTask = nil; discovering = false }
    private func begin(_ provider: KelvinMailProvider, address: KelvinMailAddress, work: Bool, days: Int, replacing: UUID? = nil) {
        guard visible, !blocked else { return }
        emailFocused = false; discovered = provider
        guard (try? KelvinMailModel.configuration(provider)) != nil else { model.message = KelvinMailError.configuration.rawValue; return }
        model.startConnect(provider, email: address, work: work, days: days, replacing: replacing) {
            try await state.authorizeVaultAccess()
            guard state.vaultAuthorized, !state.sessionExpired, UIApplication.shared.applicationState == .active else { throw KelvinMailError.denied }
            authorized = true
        }
    }
    private func closePage() {
        cancelDiscovery(); saveTask?.cancel(); saveTask = nil; saving = false; unlockGeneration = UUID(); model.close(); authorized = false; selected = nil; removal = nil; reconnect = nil; candidate = nil; candidateEmail = ""; candidateWorkspace = nil; email = ""; discovered = nil; chooseProvider = false; savedCandidates = []
    }
    private func unlock(refresh: Bool = true) async {
        guard pageVisible, !unlocking, !model.busy, UIApplication.shared.applicationState == .active else { return }
        unlocking = true; let epoch = unlockGeneration; defer { unlocking = false }
        do {
            try await state.authorizeVaultAccess()
            guard !Task.isCancelled, epoch == unlockGeneration, UIApplication.shared.applicationState == .active, state.vaultAuthorized, !state.sessionExpired else { return }
            authorized = true; model.load(); if refresh { model.startRefreshAll(onlyStale: true) }
        } catch { authorized = false; model.message = KelvinMailError.denied.rawValue }
    }
    private func saveCandidate() {
        guard visible, !blocked, let value = candidate, let workspace = candidateWorkspace, workspace == state.workspace else { candidate = nil; return }
        let mailbox = candidateEmail; candidate = nil; saving = true
        let key = mailbox + ":" + value.id, epoch = unlockGeneration
        saveTask = Task { @MainActor in
            defer { if epoch == unlockGeneration { saving = false; saveTask = nil } }
            do {
                let title = "Mail · " + String(value.domain.prefix(145)), note = t("Possible matches from message headers, not verified accounts.") + "\n" + value.domain + "\n" + mailbox
                let items = try await state.listVaultItems(workspace: workspace)
                try Task.checkCancellation()
                guard epoch == unlockGeneration, visible, state.workspace == workspace else { return }
                if !items.contains(where: { $0.kind == .secureNote && $0.title == title && $0.username == mailbox }) {
                    try await state.addVaultItem(workspace: workspace, kind: .secureNote, title: title, username: mailbox, secret: note)
                }
                if epoch == unlockGeneration { savedCandidates.insert(key); model.message = "Account clue saved in Vault" }
            } catch { if epoch == unlockGeneration { model.message = KelvinMailError.storage.rawValue } }
        }
    }
    private func providerIcon(_ provider: KelvinMailProvider) -> some View {
        Image(systemName: provider.google ? "envelope.fill" : "envelope.open.fill")
            .font(KelvinDesign.TypeScale.symbol)
            .foregroundStyle(KelvinDesign.secondaryLabel)
            .frame(minWidth: KelvinDesign.Layout.symbolColumn, minHeight: KelvinDesign.target)
            .accessibilityHidden(true)
    }
    private func configurationSheet(_ provider: KelvinMailProvider) -> some View {
        NavigationStack {
            Form {
                if let id = editing, let account = model.accounts.first(where: { $0.id == id }) {
                    Section { HStack { providerIcon(provider); Text(account.email).font(.headline) }; Picker(t("Space"), selection: $work) { Text(t("Personal")).tag(false); Text(t("Work")).tag(true) }; Picker(t("Analysis period"), selection: $days) { ForEach([30, 90, 365], id: \.self) { n in Text(n, format: .number).tag(n) } } }
                    Section { Label(t("Read-only access"), systemImage: "lock.shield"); Text(t("Mail metadata only")); Text(t("No mail sent or deleted")); Text(t("No external AI access")) }
                    Section {
                        Button(t("Save")) { model.update(id, work: work, days: days); selected = nil }
                        if Self.configuredServices.contains(provider) {
                            Button(t("Verify connection")) { model.startVerify(id); selected = nil }
                            Button(t("Reconnect")) { var current = account; current.work = work; current.days = days; reconnect = current; selected = nil }
                        } else {
                            Text(t("Mail provider is not supported yet")).foregroundStyle(.secondary)
                        }
                        Link(t("Manage provider access"), destination: URL(string: provider.google ? "https://myaccount.google.com/connections" : (provider.work ? "https://myapplications.microsoft.com/" : "https://account.live.com/consent/Manage"))!)
                        Button(t("Disconnect"), role: .destructive) { selected = nil; removal = id }
                    }
                }
            }.navigationTitle(provider.title).navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button(t("Close")) { selected = nil } } }
        }.presentationDragIndicator(.visible)
    }
}
