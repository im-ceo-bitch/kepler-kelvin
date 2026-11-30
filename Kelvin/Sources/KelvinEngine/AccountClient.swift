import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
public struct AccountInfo: Codable, Sendable, Equatable { public let accountId: UUID; public let expiresAt: Int64 }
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
    public func account(origin:String, token:String) async throws -> AccountInfo { let data = try await call("v1/account",origin:origin,token:token,method:"GET"); let account = try JSONDecoder().decode(AccountInfo.self,from:data); guard account.expiresAt > Int64(Date().timeIntervalSince1970 * 1000) else { throw KelvinError.denied }; return account }
    public func revoke(origin:String,token:String) async throws { let data = try await call("v1/session",origin:origin,token:token,method:"DELETE"); guard (try JSONSerialization.jsonObject(with:data) as? [String:Bool])?["revoked"] == true else { throw KelvinError.invalidResponse } }
    public func delete(origin:String,token:String) async throws { let data = try await call("v1/account",origin:origin,token:token,method:"DELETE"); guard (try JSONSerialization.jsonObject(with:data) as? [String:Bool])?["deleted"] == true else { throw KelvinError.invalidResponse } }
}
