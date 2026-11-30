import Foundation
import Security
import LocalAuthentication

enum SecretStore {
    static let service = "com.kepler.kelvin.vault"
    static func base(_ id: String) -> [String:Any] { [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:id] }
    static func set(_ value: String, id: String) throws {
        let bytes = Data(value.utf8)
        let query = base(id)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String:bytes] as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw DomainError.locked }
        var item = query; item[kSecValueData as String] = bytes; item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(item as CFDictionary,nil) == errSecSuccess else { throw DomainError.locked }
    }
    static func read(_ id: String) throws -> String {
        var query = base(id); query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?; let status = SecItemCopyMatching(query as CFDictionary,&result)
        guard status == errSecSuccess, let d = result as? Data, let value = String(data:d,encoding:.utf8) else { throw status == errSecItemNotFound ? DomainError.noKey : DomainError.locked }
        return value
    }
    static func remove(_ id: String) throws { let status = SecItemDelete(base(id) as CFDictionary); guard status == errSecSuccess || status == errSecItemNotFound else { throw DomainError.locked } }
    static func authenticate() async throws {
        let context = LAContext(); var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication,error:&error), try await context.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:"Доступ к Kelvin Vault") else { throw DomainError.locked }
    }
}

struct VaultCredential: Codable, Identifiable {
    var id:UUID; var service:String;var login:String;var secret:String
}
enum PasswordVault {
    private static let service="com.kepler.kelvin.passwords"
    private static func base(_ id:UUID?=nil)->[String:Any]{var q:[String:Any]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service];if let id{q[kSecAttrAccount as String]=id.uuidString};return q}
    static func list() throws -> [(UUID,String)] {
        var q=base();q[kSecReturnAttributes as String]=true;q[kSecMatchLimit as String]=kSecMatchLimitAll
        var result:CFTypeRef?;let status=SecItemCopyMatching(q as CFDictionary,&result)
        if status==errSecItemNotFound{return []};guard status==errSecSuccess,let rows=result as? [[String:Any]] else{throw DomainError.locked}
        return rows.compactMap{row in guard let account=row[kSecAttrAccount as String] as? String,let id=UUID(uuidString:account) else{return nil};return (id,row[kSecAttrLabel as String] as? String ?? "Доступ")}.sorted{$0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending}
    }
    static func put(_ credential:VaultCredential) throws {
        let data=try JSONEncoder().encode(credential);let q=base(credential.id)
        let status=SecItemUpdate(q as CFDictionary,[kSecValueData as String:data,kSecAttrLabel as String:credential.service] as CFDictionary)
        if status==errSecSuccess{return};guard status==errSecItemNotFound else{throw DomainError.locked}
        var error:Unmanaged<CFError>?;guard let acl=SecAccessControlCreateWithFlags(nil,kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,.userPresence,&error) else{throw DomainError.locked}
        var item=q;item[kSecValueData as String]=data;item[kSecAttrLabel as String]=credential.service;item[kSecAttrAccessControl as String]=acl
        guard SecItemAdd(item as CFDictionary,nil)==errSecSuccess else{throw DomainError.locked}
    }
    static func get(_ id:UUID) throws -> VaultCredential {
        var q=base(id);q[kSecReturnData as String]=true;q[kSecMatchLimit as String]=kSecMatchLimitOne;q[kSecUseOperationPrompt as String]="Открыть сохранённый доступ Kelvin"
        var result:CFTypeRef?;guard SecItemCopyMatching(q as CFDictionary,&result)==errSecSuccess,let data=result as? Data else{throw DomainError.locked};return try JSONDecoder().decode(VaultCredential.self,from:data)
    }
    static func delete(_ id:UUID) throws {let status=SecItemDelete(base(id) as CFDictionary);guard status==errSecSuccess || status==errSecItemNotFound else{throw DomainError.locked}}
}
