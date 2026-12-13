import Foundation

@main struct KelvinMailOAuthChecks {
    static func rejected(_ body: () throws -> Void) { do { try body(); fatalError("Expected rejection") } catch {} }
    static func main() throws {
        let google = try KelvinMailOAuth(provider: .gmail, client: "123-test.apps.googleusercontent.com", registeredSchemes: ["com.googleusercontent.apps.123-test"])
        let ms = try KelvinMailOAuth(provider: .microsoft365, client: "00000000-0000-0000-0000-000000000001", registeredSchemes: ["msauth.com.kelvin.ac"])
        rejected { _ = try KelvinMailOAuth(provider: .gmail, client: "", registeredSchemes: []) }
        rejected { _ = try KelvinMailOAuth(provider: .gmail, client: google.client, registeredSchemes: []) }
        for config in [google, ms] {
            let url = try config.authorization(state: "test-state", challenge: "test-challenge")
            let params = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
            precondition(params["code_challenge_method"] == "S256" && params["state"] == "test-state" && params["response_type"] == "code")
            precondition(params["scope"] == config.provider.scopes.joined(separator: " "))
            precondition(params["client_secret"] == nil)
            let base = config.redirect.absoluteString
            let code = try config.code(from: URL(string: base + "?state=test-state&code=abc")!, state: "test-state")
            precondition(code == "abc")
            for suffix in ["?state=wrong&code=abc", "?state=test-state&state=test-state&code=abc", "?state=test-state&code=abc&code=def", "?state=test-state&error=access_denied&code=abc", "?state=test-state&code=abc#fragment"] {
                rejected { _ = try config.code(from: URL(string: base + suffix)!, state: "test-state") }
            }
            rejected { _ = try config.code(from: URL(string: "evil:/oauthredirect?state=test-state&code=abc")!, state: "test-state") }
        }
        precondition(google.allows(google.provider.mailScope))
        precondition(!google.allows(google.provider.mailScope + " https://mail.google.com/"))
        precondition(!google.allows(""))
        precondition(ms.allows("Mail.ReadBasic User.Read"))
        precondition(ms.allows("https://graph.microsoft.com/Mail.ReadBasic User.Read offline_access"))
        precondition(!ms.allows("Mail.ReadBasic User.Read Mail.ReadWrite"))
        precondition(!ms.allows("Mail.ReadBasic"))
        precondition(KelvinMailProvider.outlook.authority == "consumers" && KelvinMailProvider.microsoft365.authority == "organizations")
        precondition(String(data: KelvinMailOAuth.form(["x":"a+b &c"]), encoding: .utf8) == "x=a%2Bb%20%26c")
        print("Connected Mail OAuth contract checks passed")
    }
}
