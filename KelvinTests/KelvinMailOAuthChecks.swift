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
        let address = KelvinMailAddress(" User+tag@GMAIL.COM ")!
        precondition(address.value == "User+tag@gmail.com" && address.provider == .gmail)
        precondition(address.matches("user+tag@gmail.com") && !address.matches("user@gmail.com"))
        for invalid in ["a@", "a@foo", "a..b@gmail.com", "a@foo..com", "a@-foo.com", "a@foo.com/path", "a@foo.com?x=y"] { precondition(KelvinMailAddress(invalid) == nil) }
        precondition(KelvinMailAddress("person@outlook.com")?.provider == .outlook)
        precondition(KelvinMailAddress("person@icloud.com")?.unsupportedConsumer == true)
        precondition(KelvinMailAddress("person@example.org")?.provider == nil)
        precondition(KelvinMailAddress.provider(mxHosts: ["ALT1.ASPMX.L.GOOGLE.COM."]) == .workspace)
        precondition(KelvinMailAddress.provider(mxHosts: ["company.mail.protection.outlook.com."]) == .microsoft365)
        precondition(KelvinMailAddress.provider(mxHosts: ["aspmx.l.google.com.attacker.example"]) == nil)
        precondition(KelvinMailAddress.provider(mxHosts: ["smtp.google.com", "company.mail.protection.outlook.com"]) == nil)
        let hinted = try google.authorization(state: "state", challenge: "challenge", email: address.value)
        let query = URLComponents(url: hinted, resolvingAgainstBaseURL: false)!.queryItems!
        precondition(query.first { $0.name == "login_hint" }?.value == address.value)
        precondition(query.first { $0.name == "prompt" }?.value == "consent")
        let now = Date(timeIntervalSince1970: 1_800_000_000), since = now.addingTimeInterval(-86400)
        var analysis = KelvinMailAnalysis()
        analysis.inspect(sender: "Example <noreply@example.org>", subject: "Verify your email", date: now, since: since, now: now)
        analysis.inspect(sender: "accounts@example.org", subject: "Подтвердите почту", date: now, since: since, now: now)
        analysis.inspect(sender: "billing@example.org", subject: "Subscription renewal", date: now, since: since, now: now)
        analysis.inspect(sender: "security@example.org", subject: "New sign-in", date: now, since: since, now: now)
        analysis.inspect(sender: "travel@example.org", subject: "Booking confirmation", date: now, since: since, now: now)
        analysis.inspect(sender: "old@example.org", subject: "Verify your email", date: since.addingTimeInterval(-1), since: since, now: now)
        analysis.inspect(sender: "invalid sender", subject: "Verify your email", date: now, since: since, now: now)
        precondition(analysis.inspected == 7 && analysis.matchedPeriod == 6 && analysis.findings.count == 4)
        precondition(analysis.findings.first { $0.kind == .account }?.count == 2)
        precondition(analysis.findings.allSatisfy { $0.domain == "example.org" })
        let serialized = try JSONEncoder().encode(analysis)
        precondition(!String(decoding: serialized, as: UTF8.self).contains("noreply@"))
        let restored = try JSONDecoder().decode(KelvinMailAnalysis.self, from: serialized)
        precondition(restored == analysis)
        print("Email routing, login hints, scope checks and local header analysis passed")
        print("Connected Mail OAuth contract checks passed")
    }
}
