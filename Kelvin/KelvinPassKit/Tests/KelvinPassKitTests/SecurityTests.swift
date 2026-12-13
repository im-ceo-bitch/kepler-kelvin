import Foundation
import XCTest
@testable import KelvinPassKit

final class SecurityTests: XCTestCase {
    let password = "synthetic-password-🧪"
    func document() -> KelvinDocument {
        let category = KelvinCategory(title: "private-category-marker")
        return KelvinDocument(manifest: KelvinDocumentManifest(title: "private-title-marker", createdAtMilliseconds: 1), categories: [category], records: [KelvinRecord(categoryID: category.id, kind: .digitalKey, title: "private-record-marker", createdAtMilliseconds: 1, updatedAtMilliseconds: 2, fields: [KelvinField(kind: .secretKey, label: "private-label-marker", value: "private-value-marker\n🧪")])])
    }
    func hex(_ text: String) -> Data {
        var out = Data(); var i = text.startIndex
        while i < text.endIndex { let j = text.index(i, offsetBy: 2); out.append(UInt8(text[i..<j], radix: 16)!); i = j }; return out
    }
    // Independent fixture generated using Python cryptography AESGCM/HKDF + hashlib PBKDF2.
    // Predictable nonces/keys are for this synthetic test vector ONLY.
    func testIndependentPortableWireVector() throws {
        let bytes = hex("4b454c56494e5041535301000102000100000000000927c000010000000102030405060708090a0b0c0d0e0f111111111111111111111111222222222222222222222222000000000000009633333333333333333333333350304a1f01ad109a6156a4b713d74c95ebd3e9a54128ec2ca582620bd93ee6b7307bca2f8aa1b754fd56df6a67c62e47da17e95ba1775588ddbdcfde307dc3c3089b855338601a2f70c0a74f3b374095d0166ebd1704e77673fcb3599e8571989c44bc6361972c26c280cc59c076e6b7645588d4136e8ecc9469432b2924dc57a56211a4b5ffc904821998b627714a6da4edbc31eea2aaa1144e674f70d0172efe013a289c148cea571ffc36c994b0f7220b6b9badcf61739b484853ec600f12494de21fafe671220c386b5e94570c2613d4837152aff02d0945c31b3418bcee0a6776b864f894e6a58f6fb764549b8b7752db5619d84ee0d4226b36463e40342f4b5e0c248f")
        let expected = try KelvinPassSecurityEngine.open(bytes, password: "fixture-password-🧪")
        XCTAssertEqual(expected.manifest.id.uuidString, "00000000-0000-0000-0000-000000000001")
        XCTAssertEqual(expected.manifest.title, "Interoperability fixture")
        XCTAssertEqual(expected.records.count, 1)
        XCTAssertEqual(expected.records.first?.fields.first?.value, "synthetic\n🧪")
        XCTAssertEqual(try KelvinPassSecurityEngine.recover(bytes, recoveryKey: "KPR1-AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"), expected)
        XCTAssertEqual(try KelvinPassEnvelope.decode(bytes).encoded(), bytes)
        XCTAssertThrowsError(try KelvinPassSecurityEngine.open(bytes, password: "fixture-password-🧪 "))
    }
    func testRandomRejectsInvalidAllocation() throws {
        for size in [-1, 0, 33, Int.max] {
            XCTAssertThrowsError(try KelvinCrypto.random(size)) { XCTAssertEqual($0 as? KelvinPassError, .invalidLength) }
        }
        XCTAssertEqual(try KelvinCrypto.random(32).count, 32)
    }
    func testAES256GCMKnownAnswer() throws {
        let key = Data(repeating: 0, count: 32), nonce = Data(repeating: 0, count: 12), input = Data(repeating: 0, count: 16)
        let (cipher, tag) = try KelvinCrypto.seal(input, key: key, nonce: nonce, aad: Data())
        XCTAssertEqual(cipher, hex("cea7403d4d606b6e074ec5d3baf39d18"))
        XCTAssertEqual(tag, hex("d0d1c8a799996bf0265b98b5d48ab919"))
        XCTAssertEqual(try KelvinCrypto.open(cipher, tag: tag, key: key, nonce: nonce, aad: Data()), input)
    }
    func testPBKDF2KnownAnswer() throws {
        XCTAssertEqual(try KelvinCrypto.passwordKey(Data("password".utf8), salt: Data("0123456789abcdef".utf8), kdf: .pbkdf2SHA256, iterations: 600_000, memory: 0, lanes: 1), hex("996d7c90f74a4a169cf7adef42b06848f7d1bac3e568d1cc94d4f79be1ee0263"))
    }
    func testArgon2KnownAnswerAndRoundTrip() throws {
        guard KelvinPassSecurityEngine.supportsArgon2id else { throw XCTSkip("Reviewed Argon2 library not available") }
        XCTAssertEqual(try KelvinCrypto.passwordKey(Data("password".utf8), salt: Data("0123456789abcdef".utf8), kdf: .argon2id, iterations: 3, memory: 65_536, lanes: 1), hex("daf16780dcb73e862146297fa17b81b86b480f33c0b67daef0f2c7c809c5797b"))
        let doc = document(), bytes = try KelvinPassSecurityEngine.seal(doc, password: password, kdf: .argon2id)
        XCTAssertEqual(try KelvinPassEnvelope.decode(bytes).header.kdf, .argon2id)
        XCTAssertEqual(try KelvinPassSecurityEngine.open(bytes, password: password), doc)
    }
    func testPortableRoundTripAndRandomness() throws {
        let doc = document(), a = try KelvinPassSecurityEngine.seal(doc, password: password), b = try KelvinPassSecurityEngine.seal(doc, password: password)
        XCTAssertNotEqual(a,b); let ea = try KelvinPassEnvelope.decode(a), eb = try KelvinPassEnvelope.decode(b)
        XCTAssertEqual(ea.header.kdf, .pbkdf2SHA256); XCTAssertNotEqual(ea.header.salt, eb.header.salt); XCTAssertNotEqual(ea.header.payloadNonce, eb.header.payloadNonce)
        XCTAssertEqual(try KelvinPassSecurityEngine.open(a, password: password), doc)
        XCTAssertEqual(try KelvinPassSecurityEngine.open(b, password: password), doc)
        for marker in ["private-title-marker", "private-category-marker", "private-record-marker", "private-label-marker", "private-value-marker", password] { XCTAssertNil(a.range(of: Data(marker.utf8))) }
    }
    func testWrongPasswordAndRecovery() throws {
        let doc = document(), recovery = try KelvinPassSecurityEngine.generateRecoveryKey()
        let bytes = try KelvinPassSecurityEngine.seal(doc, password: password, recoveryKey: recovery)
        XCTAssertEqual(try KelvinPassSecurityEngine.recover(bytes, recoveryKey: recovery), doc)
        XCTAssertEqual(try KelvinPassSecurityEngine.open(bytes, password: password), doc)
        XCTAssertThrowsError(try KelvinPassSecurityEngine.open(bytes, password: password + " ")) { XCTAssertEqual($0 as? KelvinPassError, .authenticationFailed) }
        XCTAssertThrowsError(try KelvinPassSecurityEngine.recover(bytes, recoveryKey: KelvinPassSecurityEngine.generateRecoveryKey())) { XCTAssertEqual($0 as? KelvinPassError, .authenticationFailed) }
        XCTAssertThrowsError(try KelvinPassSecurityEngine.recover(bytes, recoveryKey: recovery + "=")) { XCTAssertEqual($0 as? KelvinPassError, .invalidRecoveryKey) }
    }
    func testTamperingEveryRegion() throws {
        let recovery = try KelvinPassSecurityEngine.generateRecoveryKey(), bytes = try KelvinPassSecurityEngine.seal(document(), password: password, recoveryKey: recovery)
        // Header (salt, nonces), password slot, recovery slot, ciphertext, final tag.
        for offset in [28, 44, 56, 76, 88, 135, 136, 183, 184, bytes.count - 17, bytes.count - 1] {
            var tampered = bytes; tampered[offset] ^= 1
            XCTAssertThrowsError(try KelvinPassSecurityEngine.recover(tampered, recoveryKey: recovery), "offset \(offset)")
            XCTAssertThrowsError(try KelvinPassSecurityEngine.open(tampered, password: password), "offset \(offset)")
        }
    }
    func testNoRecoveryAndInvalidPassword() throws {
        let bytes = try KelvinPassSecurityEngine.seal(document(), password: password)
        XCTAssertThrowsError(try KelvinPassSecurityEngine.recover(bytes, recoveryKey: KelvinPassSecurityEngine.generateRecoveryKey())) { XCTAssertEqual($0 as? KelvinPassError, .recoveryUnavailable) }
        XCTAssertThrowsError(try KelvinPassSecurityEngine.seal(document(), password: "short")) { XCTAssertEqual($0 as? KelvinPassError, .invalidPassword) }
        XCTAssertThrowsError(try KelvinPassSecurityEngine.seal(document(), password: String(repeating: "a", count: 1025)))
    }
    func testIndependentLegacyFixture() throws {
        struct Wallet: Decodable { let version: Int; let items: [Item] }
        struct Item: Decodable { let title: String; let secret: String }
        let bytes = hex("4b454c56494e50415353003130313233343536373839616263646566000102030405060708090a0b24cf89a4060b73fdd7d4885b775592b29d70affd770ceb2af9dcf476fa02f2beccc5ab9bcf0077f5b6c6618862b6aa29a7bc95cf29b77675e0ced24b9eddf83d3feeac776da709e23f9f4df498d55266fd2914375de8dfd0b3450ee10537")
        XCTAssertTrue(KelvinLegacyArchive.recognizes(bytes))
        let payload = try KelvinLegacyArchive.decode(Wallet.self, from: bytes, password: "legacy-fixture-password")
        XCTAssertEqual(payload.version, 1); XCTAssertEqual(payload.items.first?.secret, "legacy-synthetic-secret")
        XCTAssertThrowsError(try KelvinLegacyArchive.decode(Wallet.self, from: bytes, password: "incorrect"))
        var mutated = bytes; mutated[mutated.count-1] ^= 1
        XCTAssertThrowsError(try KelvinLegacyArchive.decode(Wallet.self, from: mutated, password: "legacy-fixture-password"))
        XCTAssertThrowsError(try KelvinPassSecurityEngine.open(bytes, password: "legacy-fixture-password"))
    }
    func testRenamedRealCiphertext() throws {
        let doc = document(), bytes = try KelvinPassSecurityEngine.seal(doc, password: password)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        for ext in ["txt", "json", "zip", "pdf", "kelvinpass"] {
            let url = folder.appendingPathComponent("fixture.\(ext)"); try bytes.write(to: url)
            XCTAssertEqual(try KelvinPassSecurityEngine.open(KelvinPassFile.readEnvelope(from: url), password: password), doc)
            XCTAssertNil(try Data(contentsOf: url).range(of: Data("private-value-marker".utf8)))
        }
    }
}
