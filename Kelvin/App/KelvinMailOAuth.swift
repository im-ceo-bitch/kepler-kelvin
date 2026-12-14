import Foundation

// Pure OAuth contract: no tokens, networking or application state.
enum KelvinMailProvider: String, Codable, CaseIterable, Identifiable {
    case gmail, workspace, outlook, microsoft365
    var id: String { rawValue }
    var title: String { switch self { case .gmail: return "Gmail"; case .workspace: return "Google Workspace"; case .outlook: return "Outlook"; case .microsoft365: return "Microsoft 365" } }
    var google: Bool { self == .gmail || self == .workspace }
    var work: Bool { self == .workspace || self == .microsoft365 }
    var authority: String { self == .outlook ? "consumers" : "organizations" }
    var family: String { google ? "google" : "microsoft" }
    var mailScope: String { google ? "https://www.googleapis.com/auth/gmail.metadata" : "Mail.ReadBasic" }
    var scopes: [String] { google ? [mailScope] : ["offline_access", "User.Read", mailScope] }
    var authorize: URL { URL(string: google ? "https://accounts.google.com/o/oauth2/v2/auth" : "https://login.microsoftonline.com/\(authority)/oauth2/v2.0/authorize")! }
    var token: URL { URL(string: google ? "https://oauth2.googleapis.com/token" : "https://login.microsoftonline.com/\(authority)/oauth2/v2.0/token")! }
    var profile: URL { URL(string: google ? "https://gmail.googleapis.com/gmail/v1/users/me/profile" : "https://graph.microsoft.com/v1.0/me?$select=id,mail,userPrincipalName")! }
}

enum KelvinMailError: String, Error {
    case configuration = "Provider not configured"
    case denied = "Mail access denied"
    case response = "Invalid provider response"
    case storage = "Mail storage unavailable"
    case network = "Mail connection failed"
    case duplicate = "Mailbox already connected"
    case mismatch = "Choose the original mailbox"
    case cancelled = "Cancelled"
    case expired = "Reconnect required"
    case presentation = "Unable to open provider sign-in"
    case timeout = "Mail connection timed out"
    case providerAccess = "Mail provider refused access"
    case unsupported = "Mail provider is not supported yet"
    case emailMismatch = "The authorized email differs from the entered address"
    case rateLimited = "Mail provider is busy. Try again later"
}

struct KelvinMailOAuth {
    let provider: KelvinMailProvider
    let client: String
    let redirect: URL
    init(provider: KelvinMailProvider, client: String, registeredSchemes: [String]) throws {
        self.provider = provider; self.client = client
        let scheme: String
        if provider.google {
            guard client.range(of: #"^[0-9]+-[A-Za-z0-9_-]+\.apps\.googleusercontent\.com$"#, options: .regularExpression) != nil else { throw KelvinMailError.configuration }
            scheme = client.split(separator: ".").reversed().joined(separator: ".")
            guard let url = URL(string: scheme + ":/oauthredirect") else { throw KelvinMailError.configuration }; redirect = url
        } else {
            guard UUID(uuidString: client) != nil else { throw KelvinMailError.configuration }
            scheme = "msauth.com.kelvin.ac"
            redirect = URL(string: scheme + "://auth")!
        }
        guard registeredSchemes.contains(scheme) else { throw KelvinMailError.configuration }
    }
    func authorization(state: String, challenge: String, email: String? = nil) throws -> URL {
        var params = ["client_id": client, "redirect_uri": redirect.absoluteString, "response_type": "code", "scope": provider.scopes.joined(separator: " "), "state": state, "code_challenge": challenge, "code_challenge_method": "S256", "prompt": "select_account"]
        if let email { params["login_hint"] = email; params.removeValue(forKey: "prompt") }
        if provider.google { params["access_type"] = "offline"; params["prompt"] = email == nil ? "consent select_account" : "consent" }
        else { params["response_mode"] = "query" }
        var parts = URLComponents(url: provider.authorize, resolvingAgainstBaseURL: false)!
        parts.queryItems = params.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = parts.url else { throw KelvinMailError.configuration }; return url
    }
    func code(from callback: URL, state: String) throws -> String {
        guard let c = URLComponents(url: callback, resolvingAgainstBaseURL: false), let expected = URLComponents(url: redirect, resolvingAgainstBaseURL: false), c.scheme == expected.scheme, c.host == expected.host, c.path == expected.path, c.port == nil, c.user == nil, c.password == nil, c.fragment == nil else { throw KelvinMailError.denied }
        let items = c.queryItems ?? []
        func one(_ key: String) -> String? { let values = items.filter { $0.name == key }; return values.count == 1 ? values[0].value : nil }
        guard !items.contains(where: { $0.name == "error" }), one("state") == state, let code = one("code"), !code.isEmpty, code.utf8.count <= 8192 else { throw KelvinMailError.denied }; return code
    }
    static func form(_ params: [String: String]) -> Data {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed)! }
        return Data(params.sorted(by: { $0.key < $1.key }).map { encode($0.key) + "=" + encode($0.value) }.joined(separator: "&").utf8)
    }
    func allows(_ scope: String) -> Bool {
        let granted = Set(scope.split(separator: " ").map { $0.lowercased().replacingOccurrences(of: "https://graph.microsoft.com/", with: "") })
        let required = provider.google ? [provider.mailScope.lowercased()] : ["mail.readbasic", "user.read"]
        // Do not retain credentials with broader mail access or unexpected API permissions.
        let allowed = Set(required + (provider.google ? [] : ["offline_access", "openid", "profile", "email"]))
        return Set(required).isSubset(of: granted) && granted.isSubset(of: allowed)
    }
}

// Email-first routing. Unknown/custom domains require explicit provider confirmation.
struct KelvinMailAddress {
    let value: String
    let domain: String
    init?(_ raw: String) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard value.utf8.count <= 254, parts.count == 2, !parts[0].isEmpty, parts[0].utf8.count <= 64,
              !parts[0].hasPrefix("."), !parts[0].hasSuffix("."), !parts[0].contains(".."),
              parts[0].range(of: #"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+$"#, options: .regularExpression) != nil else { return nil }
        let domain = parts[1].lowercased()
        let labels = domain.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && !$0.hasPrefix("-") && !$0.hasSuffix("-") && $0.range(of: #"^[a-z0-9-]+$"#, options: .regularExpression) != nil }) else { return nil }
        self.value = String(parts[0]) + "@" + domain; self.domain = domain
    }
    var provider: KelvinMailProvider? {
        if ["gmail.com", "googlemail.com"].contains(domain) { return .gmail }
        if ["outlook.com", "hotmail.com", "live.com", "msn.com", "outlook.fr", "hotmail.co.uk", "hotmail.fr", "live.co.uk"].contains(domain) { return .outlook }
        return nil
    }
    var unsupportedConsumer: Bool { ["icloud.com", "me.com", "mac.com", "yahoo.com", "ymail.com", "aol.com", "proton.me", "protonmail.com"].contains(domain) }
    static func provider(mxHosts: [String]) -> KelvinMailProvider? {
        let hosts = mxHosts.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        func matches(_ h: String, _ suffix: String) -> Bool { h == suffix || h.hasSuffix("." + suffix) }
        let google = hosts.contains { matches($0, "aspmx.l.google.com") || matches($0, "googlemail.com") || $0 == "smtp.google.com" }
        let microsoft = hosts.contains { matches($0, "mail.protection.outlook.com") }
        guard google != microsoft else { return nil }
        return google ? .workspace : .microsoft365
    }
    func matches(_ verified: String) -> Bool {
        guard let other = Self(verified) else { return false }
        // Do not strip dots, plus tags or assume aliases are equivalent.
        return value.caseInsensitiveCompare(other.value) == .orderedSame
    }
}

// Local, conservative classification of message headers. Never infer a verified account,
// subscription status or genuine security incident from a subject line alone.
enum KelvinMailFindingKind: String, CaseIterable, Hashable, Codable, Sendable {
    case account = "Account clues", subscription = "Subscription clues", security = "Security notices", travel = "Travel and document clues"
}
struct KelvinMailFinding: Identifiable, Codable, Equatable, Sendable {
    let kind: KelvinMailFindingKind
    let domain: String
    var count: Int
    var id: String { kind.rawValue + ":" + domain }
}
struct KelvinMailAnalysis: Codable, Equatable, Sendable {
    var inspected = 0
    var matchedPeriod = 0
    var partial = false
    var findings: [KelvinMailFinding] = []
    mutating func inspect(sender: String, subject: String, date: Date?, since: Date, now: Date) {
        inspected += 1
        guard let date, date >= since, date <= now.addingTimeInterval(300) else { return }
        matchedPeriod += 1
        let address = sender.lastIndex(of: "<").flatMap { start -> String? in
            guard let end = sender[start...].firstIndex(of: ">") else { return nil }
            return String(sender[sender.index(after: start)..<end])
        } ?? sender
        guard let mailbox = KelvinMailAddress(address) else { return }
        let text = String(subject.prefix(1024)).lowercased()
        let patterns: [(KelvinMailFindingKind, [String])] = [
            (.account, ["verify your email", "confirm your email", "welcome to", "account created", "registration confirmation", "подтвердите почту", "подтвердите email", "регистрация", "аккаунт создан"]),
            (.subscription, ["subscription", "renewal", "invoice", "receipt", "payment confirmation", "подписк", "продление", "квитанция", "счет на оплату", "счёт на оплату"]),
            (.security, ["security alert", "new sign-in", "new login", "password reset", "verification code", "новый вход", "сброс пароля", "код подтверждения", "безопасност"]),
            (.travel, ["booking confirmation", "boarding pass", "e-ticket", "reservation confirmation", "itinerary", "бронирован", "посадочный талон", "электронный билет"])
        ]
        for (kind, words) in patterns where words.contains(where: { text.contains($0) }) {
            let id = kind.rawValue + ":" + mailbox.domain
            if let index = findings.firstIndex(where: { $0.id == id }) { findings[index].count += 1 }
            else { findings.append(.init(kind: kind, domain: mailbox.domain, count: 1)) }
        }
    }
}
