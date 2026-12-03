import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
public struct AccountInfo: Codable, Sendable, Equatable { public let accountId: UUID; public let expiresAt: Int64 }
public struct BusinessPairCode: Codable, Sendable { public let code: String; public let expiresAt: Int64 }
public struct TelegramPairLink: Codable, Sendable { public let url: URL; public let expiresAt: Int64 }
public struct AccountClient: Sendable {
    private let transport: any HTTPTransport
    public init(transport: any HTTPTransport = URLTransport()) { self.transport = transport }
    public static func origin(_ text:String) throws -> URL {
        guard let c = URLComponents(string:text), c.scheme == "https", let host = c.host, !host.isEmpty, c.user == nil, c.password == nil, c.query == nil, c.fragment == nil, c.path.isEmpty || c.path == "/", let url = c.url else { throw KelvinError.invalidInput }; return url
    }
    private func call(_ path:String, origin:String, token:String, method:String) async throws -> Data {
        guard token.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil else { throw KelvinError.invalidInput }
        let url = try Self.origin(origin).appendingPathComponent(path)
        var req = URLRequest(url:url); req.httpMethod = method; req.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization")
        let (data,status) = try await transport.send(req); try Task.checkCancellation(); guard (200..<300).contains(status) else { throw KelvinError.http(status) }; guard data.count <= 65_536 else { throw KelvinError.invalidResponse }; return data
    }
    public func pairTelegram(origin: String, token: String) async throws -> TelegramPairLink {
        let link = try JSONDecoder().decode(TelegramPairLink.self,from:try await call("v1/telegram/pair",origin:origin,token:token,method:"POST"))
        guard let c = URLComponents(url:link.url,resolvingAgainstBaseURL:false), c.scheme == "https", c.host == "t.me", c.port == nil, c.user == nil, c.password == nil, c.fragment == nil, c.path.range(of:"^/[A-Za-z0-9_]{5,32}$",options:.regularExpression) != nil, let query = c.queryItems, query.count == 1, query[0].name == "start", query[0].value?.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil, link.expiresAt > Int64(Date().timeIntervalSince1970*1000) else { throw KelvinError.invalidResponse }; return link
    }
    public func telegramLinked(origin: String, token: String, unlink: Bool = false) async throws -> Bool {
        let data = try await call("v1/telegram/link",origin:origin,token:token,method:unlink ? "DELETE" : "GET"); guard let obj = try JSONSerialization.jsonObject(with:data) as? [String:Bool], let linked = obj["linked"], !unlink || !linked else { throw KelvinError.invalidResponse }; return linked
    }
    public func businessPair(origin: String, token: String) async throws -> BusinessPairCode {
        let result = try JSONDecoder().decode(BusinessPairCode.self, from: try await call("v1/business/pair",origin:origin,token:token,method:"POST"))
        guard result.code.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil, result.expiresAt > Int64(Date().timeIntervalSince1970*1000) else { throw KelvinError.invalidResponse }; return result
    }
    public func revokeBusiness(origin: String, token: String) async throws {
        let data = try await call("v1/business/pair",origin:origin,token:token,method:"DELETE")
        guard (try JSONSerialization.jsonObject(with:data) as? [String:Bool])?["revoked"] == true else { throw KelvinError.invalidResponse }
    }
    public func account(origin:String, token:String) async throws -> AccountInfo { let data = try await call("v1/account",origin:origin,token:token,method:"GET"); let account = try JSONDecoder().decode(AccountInfo.self,from:data); guard account.expiresAt > Int64(Date().timeIntervalSince1970 * 1000) else { throw KelvinError.denied }; return account }
    public func revoke(origin:String,token:String) async throws { let data = try await call("v1/session",origin:origin,token:token,method:"DELETE"); guard (try JSONSerialization.jsonObject(with:data) as? [String:Bool])?["revoked"] == true else { throw KelvinError.invalidResponse } }
    public func delete(origin:String,token:String) async throws { let data = try await call("v1/account",origin:origin,token:token,method:"DELETE"); guard (try JSONSerialization.jsonObject(with:data) as? [String:Bool])?["deleted"] == true else { throw KelvinError.invalidResponse } }
}
