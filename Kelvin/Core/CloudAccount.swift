import Foundation
import AuthenticationServices

struct AccountSession: Codable {
    var accountID:String; var deviceID:String; var token:String; var expiresAt:Int
}
struct AccountInfo: Codable {var accountID:String;var deviceID:String;var name:String}
struct AccountChallenge: Codable {var nonce:String;var expiresIn:Int}
struct AccountResult: Codable {var revoked:Bool?;var deleted:Bool?}

enum AccountAPI {
    static var base:URL? {
        guard let raw=Bundle.main.object(forInfoDictionaryKey:"KelvinBackendURL") as? String, let c=URLComponents(string:raw),c.scheme=="https",c.host != nil,c.user==nil,c.password==nil,c.query==nil,c.fragment==nil,(c.path.isEmpty || c.path=="/") else{return nil};return c.url
    }
    static func call<T:Decodable>(_ path:String,method:String="GET",body:[String:String]?=nil,token:String?=nil) async throws -> T {
        guard let base else{throw DomainError.missing}
        var req=URLRequest(url:base.appendingPathComponent(path),timeoutInterval:30);req.httpMethod=method
        if let body{req.setValue("application/json",forHTTPHeaderField:"Content-Type");req.httpBody=try JSONEncoder().encode(body)}
        if let token{req.setValue("Bearer \(token)",forHTTPHeaderField:"Authorization")}
        let session=URLSession(configuration:.ephemeral,delegate:NoRedirect(),delegateQueue:nil);defer{session.invalidateAndCancel()}
        let (data,response)=try await session.data(for:req);guard let http=response as? HTTPURLResponse else{throw DomainError.invalidResponse};guard (200...299).contains(http.statusCode) else{throw DomainError.http(http.statusCode)};guard data.count<65536 else{throw DomainError.tooLarge};return try JSONDecoder().decode(T.self,from:data)
    }
    static func session() throws -> AccountSession {
        let raw=try SecretStore.read("cloudflare.session");let value=try JSONDecoder().decode(AccountSession.self,from:Data(raw.utf8));guard value.expiresAt>Int(Date().timeIntervalSince1970) else{throw DomainError.locked};return value
    }
    static func persist(_ session:AccountSession) throws {let data=try JSONEncoder().encode(session);try SecretStore.set(String(decoding:data,as:UTF8.self),id:"cloudflare.session")}
}
