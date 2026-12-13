import Foundation
import CKelvinCrypto
#if canImport(CryptoKit)
import CryptoKit
import Security
#endif

// Best effort for uniquely held Data; Swift copies and Strings cannot be reliably erased.
extension Data {
    mutating func kelvinErase() { withUnsafeMutableBytes { raw in if let p = raw.baseAddress { kelvin_clear(p, raw.count) } }; removeAll(keepingCapacity: false) }
}
enum KelvinCrypto {
    static var argon2Available: Bool { kelvin_argon2_available() == 1 }
    static func random(_ count: Int) throws -> Data {
        // All protocol random values are at most 32 bytes. Reject invalid requests before allocation or pointer use.
        guard (1...32).contains(count) else { throw KelvinPassError.invalidLength }
        var bytes = Data(count: count)
        let ok = bytes.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Bool in
            #if canImport(CryptoKit)
            return SecRandomCopyBytes(kSecRandomDefault, count, raw.baseAddress!) == errSecSuccess
            #else
            return kelvin_random(raw.bindMemory(to: UInt8.self).baseAddress, count) == 1
            #endif
        }
        guard ok else { bytes.kelvinErase(); throw KelvinPassError.randomFailure }; return bytes
    }
    static func passwordKey(_ password: Data, salt: Data, kdf: KelvinPasswordKDF, iterations: UInt32, memory: UInt32, lanes: UInt16) throws -> Data {
        guard !password.isEmpty, password.count <= 1024, salt.count == 16 else { throw KelvinPassError.invalidPassword }
        if kdf == .argon2id && !argon2Available { throw KelvinPassError.cryptoUnavailable }
        var key = Data(count: 32)
        let ok = key.withUnsafeMutableBytes { out in password.withUnsafeBytes { pw in salt.withUnsafeBytes { s in
            let p = pw.bindMemory(to: UInt8.self).baseAddress, sp = s.bindMemory(to: UInt8.self).baseAddress, o = out.bindMemory(to: UInt8.self).baseAddress
            switch kdf {
            case .argon2id: return kelvin_argon2id(iterations, memory, UInt32(lanes), p, password.count, sp, salt.count, o) == 0
            case .pbkdf2SHA256: return kelvin_pbkdf2(iterations, p, password.count, sp, salt.count, o) == 1
            }
        } } }
        guard ok else { key.kelvinErase(); throw KelvinPassError.cryptoUnavailable }; return key
    }
    static func hmac(_ data: Data, key: Data) throws -> Data {
        #if canImport(CryptoKit)
        return Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
        #else
        var out = Data(count: 32)
        let ok = out.withUnsafeMutableBytes { o in key.withUnsafeBytes { k in data.withUnsafeBytes { d in
            kelvin_hmac_sha256(k.bindMemory(to: UInt8.self).baseAddress, key.count, d.bindMemory(to: UInt8.self).baseAddress, data.count, o.bindMemory(to: UInt8.self).baseAddress) == 1
        } } }
        guard ok else { out.kelvinErase(); throw KelvinPassError.cryptoUnavailable }; return out
        #endif
    }
    static func recoveryWrappingKey(_ secret: Data, salt: Data) throws -> Data {
        // RFC 5869 HKDF-SHA256 extract + single expand block, dedicated domain.
        var prk = try hmac(secret, key: salt); defer { prk.kelvinErase() }
        return try hmac(Data("KelvinPass/v1/recovery-wrap".utf8) + Data([1]), key: prk)
    }
    static func seal(_ clear: Data, key: Data, nonce: Data, aad: Data) throws -> (Data, Data) {
        guard key.count == 32, nonce.count == 12, !clear.isEmpty else { throw KelvinPassError.invalidLength }
        #if canImport(CryptoKit)
        let box = try AES.GCM.seal(clear, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
        return (box.ciphertext, box.tag)
        #else
        var cipher = Data(count: clear.count), tag = Data(count: 16)
        let ok = cipher.withUnsafeMutableBytes { c in tag.withUnsafeMutableBytes { t in key.withUnsafeBytes { k in nonce.withUnsafeBytes { n in aad.withUnsafeBytes { a in clear.withUnsafeBytes { p in
            kelvin_gcm_seal(k.bindMemory(to: UInt8.self).baseAddress, n.bindMemory(to: UInt8.self).baseAddress, a.bindMemory(to: UInt8.self).baseAddress, aad.count, p.bindMemory(to: UInt8.self).baseAddress, clear.count, c.bindMemory(to: UInt8.self).baseAddress, t.bindMemory(to: UInt8.self).baseAddress) == 1
        } } } } } }
        guard ok else { throw KelvinPassError.cryptoUnavailable }; return (cipher, tag)
        #endif
    }
    static func open(_ cipher: Data, tag: Data, key: Data, nonce: Data, aad: Data) throws -> Data {
        guard key.count == 32, nonce.count == 12, tag.count == 16, !cipher.isEmpty else { throw KelvinPassError.authenticationFailed }
        #if canImport(CryptoKit)
        do { return try AES.GCM.open(AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: cipher, tag: tag), using: SymmetricKey(data: key), authenticating: aad) }
        catch { throw KelvinPassError.authenticationFailed }
        #else
        var clear = Data(count: cipher.count)
        let ok = clear.withUnsafeMutableBytes { p in key.withUnsafeBytes { k in nonce.withUnsafeBytes { n in aad.withUnsafeBytes { a in cipher.withUnsafeBytes { c in tag.withUnsafeBytes { t in
            kelvin_gcm_open(k.bindMemory(to: UInt8.self).baseAddress, n.bindMemory(to: UInt8.self).baseAddress, a.bindMemory(to: UInt8.self).baseAddress, aad.count, c.bindMemory(to: UInt8.self).baseAddress, cipher.count, p.bindMemory(to: UInt8.self).baseAddress, t.bindMemory(to: UInt8.self).baseAddress) == 1
        } } } } } }
        guard ok else { clear.kelvinErase(); throw KelvinPassError.authenticationFailed }; return clear
        #endif
    }
}
