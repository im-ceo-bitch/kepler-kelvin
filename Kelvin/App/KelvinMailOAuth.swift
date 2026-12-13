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
    func authorization(state: String, challenge: String) throws -> URL {
        var params = ["client_id": client, "redirect_uri": redirect.absoluteString, "response_type": "code", "scope": provider.scopes.joined(separator: " "), "state": state, "code_challenge": challenge, "code_challenge_method": "S256", "prompt": "select_account"]
        if provider.google { params["access_type"] = "offline"; params["prompt"] = "consent select_account" }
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
