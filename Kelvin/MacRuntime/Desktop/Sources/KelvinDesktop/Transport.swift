import Foundation
import Security
import DesktopCore

// Only the dedicated Agents pairing code is stored; never an OpenAI/OpenClaw credential.
enum PairingVault {
    static let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"com.kelvin.ac.desktop.agents-ui", kSecAttrAccount as String:"owner", kSecAttrSynchronizable as String:false]
    static func load() -> Pairing? {
        var q=query; q[kSecReturnData as String]=true; q[kSecMatchLimit as String]=kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&item)==errSecSuccess, let data=item as? Data,
              let stored=try? JSONDecoder().decode(Pairing.self,from:data) else { return nil }
        return Pairing(origin:stored.origin.absoluteString,token:stored.token)
    }
    static func save(_ value: Pairing) -> Bool {
        guard let data=try? JSONEncoder().encode(value) else { return false }
        let result=SecItemUpdate(query as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if result==errSecSuccess { return true }
        guard result==errSecItemNotFound else { return false }
        var q=query; q[kSecValueData as String]=data
        return SecItemAdd(q as CFDictionary,nil)==errSecSuccess
    }
    static func remove() -> Bool { let result=SecItemDelete(query as CFDictionary); return result==errSecSuccess || result==errSecItemNotFound }
}
final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
enum TransportError: LocalizedError {
    case response, denied(Int), backend
    var errorDescription: String? { switch self { case .response: return "Invalid Agents service response."; case .denied(let code): return "Agents service returned HTTP \(code). Check pairing or inspect current state before retrying."; case .backend: return "This desktop requires the OpenClaw Studio backend." } }
}
final class Transport {
    let pairing: Pairing
    private let session: URLSession
    init(_ pairing: Pairing) {
        self.pairing=pairing
        let config=URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies=false; config.httpCookieStorage=nil; config.urlCache=nil; config.urlCredentialStorage=nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData; config.timeoutIntervalForRequest=40; config.timeoutIntervalForResource=45
        session=URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
    }
    deinit { session.invalidateAndCancel() }
    func call<T:Decodable>(_ operation: DesktopCore.Operation,id: String?=nil,as type:T.Type) async throws -> T {
        let url=pairing.origin.appendingPathComponent("api/desktop")
        var request=URLRequest(url:url); request.httpMethod="POST"
        request.setValue("Bearer "+pairing.token,forHTTPHeaderField:"Authorization")
        request.setValue(pairing.originHeader,forHTTPHeaderField:"Origin")
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.httpBody=try JSONEncoder().encode(RequestBody(operation,id:id))
        let (data,raw)=try await session.data(for:request)
        guard let response=raw as? HTTPURLResponse, response.url==url else { throw TransportError.response }
        guard response.statusCode==200 else { throw TransportError.denied(response.statusCode) }
        guard data.count<=4_000_000, response.mimeType=="application/json" else { throw TransportError.response }
        return try JSONDecoder().decode(T.self,from:data)
    }
}
