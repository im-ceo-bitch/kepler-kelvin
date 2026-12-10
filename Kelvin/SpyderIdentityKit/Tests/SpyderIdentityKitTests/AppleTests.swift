#if canImport(CryptoKit) && canImport(Security) && canImport(BIP39MnemonicKit)
import XCTest
@testable import SpyderIdentityKit
final class AppleTests: XCTestCase {
    func testWalletCompatibility() throws {
        let phrase = String(repeating: "abandon ", count: 23) + "art"
        XCTAssertEqual(try SpyderIdentity.identityID(phrase), "36a9900ad2acddb5903c2974e3656f042cc524e85b7830e4d8fb006ec19303e1")
        XCTAssertThrowsError(try SpyderIdentity.canonicalPhrase(String(repeating: "abandon ", count: 24)))
        XCTAssertEqual(try SpyderIdentity.generatePhrase().split(separator: " ").count, 24)
    }
}
#endif
