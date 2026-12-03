import Foundation
import XCTest
import CryptoKit
@testable import SpyderCore

final class PairingTests: XCTestCase {
    private let phrase = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon art"
    private func offer(_ session: PersonalPairingSession) throws -> PersonalPairingOffer {
        try PersonalPairingIssuer.issue(requestCode: session.requestCode, confirmedCode: session.verificationCode,
            phrase: phrase, expectedIdentityID: PersonalIdentity.identityID(phrase))
    }
    func testRoundTripAndRecipientBinding() throws {
        let session = try PersonalPairingSession()
        let response = try offer(session)
        let preview = try session.inspect(responseCode: response.code)
        XCTAssertEqual(preview.identityID, try PersonalIdentity.identityID(phrase))
        XCTAssertEqual(preview.confirmationCode, response.confirmationCode)
        XCTAssertThrowsError(try PersonalPairingSession().inspect(responseCode: response.code))
    }
    func testWrongComparisonAndWrongIdentity() throws {
        let session = try PersonalPairingSession()
        XCTAssertThrowsError(try PersonalPairingIssuer.issue(requestCode: session.requestCode, confirmedCode: "0000000000000000", phrase: phrase, expectedIdentityID: PersonalIdentity.identityID(phrase)))
        XCTAssertThrowsError(try PersonalPairingIssuer.issue(requestCode: session.requestCode, confirmedCode: session.verificationCode, phrase: phrase, expectedIdentityID: String(repeating: "0", count: 64)))
    }
    private func mutate(_ text: String, prefix: String, key: String, value: Any) throws -> String {
        let data = try XCTUnwrap(Data(base64Encoded: String(text.dropFirst(prefix.count))))
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        fields[key] = value
        return prefix + (try JSONSerialization.data(withJSONObject: fields)).base64EncodedString()
    }
    func testTamperAndBounds() throws {
        let session = try PersonalPairingSession()
        let response = try offer(session)
        XCTAssertThrowsError(try PersonalPairingIssuer.verificationCode(for: mutate(session.requestCode, prefix: "SPP1-REQ:", key: "agreementKey", value: Data(repeating: 42, count: 32).base64EncodedString())))
        XCTAssertThrowsError(try PersonalPairingIssuer.verificationCode(for: String(repeating: "A", count: 8193)))
        XCTAssertThrowsError(try session.inspect(responseCode: mutate(response.code, prefix: "SPP1-RES:", key: "sealed", value: Data(repeating: 42, count: 128).base64EncodedString())))
        XCTAssertThrowsError(try session.inspect(responseCode: mutate(response.code, prefix: "SPP1-RES:", key: "version", value: 2)))
    }
    func testExpiredSignedRequest() throws {
        let key = Curve25519.Signing.PrivateKey()
        let agreement = Curve25519.KeyAgreement.PrivateKey()
        let unsigned = PairingRequest(version: 1, nonce: Data(repeating: 1, count: 32), issued: 1, expires: 301,
            signingKey: key.publicKey.rawRepresentation, agreementKey: agreement.publicKey.rawRepresentation, proof: Data())
        let signed = PairingRequest(version: 1, nonce: unsigned.nonce, issued: unsigned.issued, expires: unsigned.expires,
            signingKey: unsigned.signingKey, agreementKey: unsigned.agreementKey, proof: try key.signature(for: unsigned.message))
        XCTAssertNoThrow(try signed.validate(now: 300))
        XCTAssertThrowsError(try signed.validate(now: 301))
        XCTAssertThrowsError(try signed.validate(now: 0 + 1000))
    }
    // Fixture independently constructed with Python cryptography, not the Swift issuer.
    func testIndependentWireVector() throws {
        let session = try PersonalPairingSession(signing: Curve25519.Signing.PrivateKey(rawRepresentation: Data((0..<32).map { UInt8($0) })),
            agreement: Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data((32..<64).map { UInt8($0) })),
            nonce: Data((96..<128).map { UInt8($0) }), issued: 1700000000)
        XCTAssertEqual(session.verificationCode, "FF0AB147DDE6021B")
        let response = "SPP1-RES:eyJ2ZXJzaW9uIjoxLCJyZXF1ZXN0SGFzaCI6IkNRVjVVUmdITnl2VU41ZTEwbC9HSFpJUVI0bmJVWlkvcUgvMHNTWktKaW89IiwiaWRlbnRpdHlLZXkiOiJOcW1RQ3RLczNiV1FQQ2wwNDJWdkJDekZKT2hiZUREazJQc0Fic0dUQStFPSIsInNlbmRlcktleSI6ImVhWXg3dDRiK2NtUEVnTXMzcTNRNTZCNU9ZL0hocmlNeUVic2lhK0ZwUm89Iiwic2VhbGVkIjoiQUFFQ0F3UUZCZ2NJQ1FvTHlWM1loQWkxZktWKzAyclVhVHBhdnNYU2gvZGROUElaTGNJcmMveGhLYk82ZEYyZTlWZFFVOE9HT00zbW4yemNQZHcybmk4ZEhtMjFLclNQeEpRNmxlOWFtZFNXRU95V1VCcysxSEt4ZkF1OXYreTI2VGRmdXkvRzlYS09KVW1oa3dpWU9kYlQvZzRZWDRoN0JDWWlEcm0vWHU4K0VNV3ZlVXk2OWpTanlMNVVWOWg5YWRUQzZLQkxCV29HNU5UL0xsb2Y0b2pJMkFQaFBwNFRsdDg3N3lTVXo2QzhvRlpicVFkWXp0VWRpZFI1ZnJGZmVUd2h5SWtLa0RmTE5ZNll5UEZxQjdKMFhPZnlSeTRNdVhkbEcya1BIRGFxM2pUVjdYSnY4OWIrVnY0YjZBZkE5SGZPdkk1R09lSDhNMGoxbWhIdy85Unk5MncvTldYeXBmOHpPcDQ2bnBPSzF3d1lCOEdkNDJCcE1QbERqb2YrQ1Y2ckxSMHNYam9QQlNtajNHWkdVblREMHlybzArNitxRXpzTFBOOXoyUUxRMGVjUVJZN0hNOXJyVWVwU3cwWHpKOHlMc3dOTHkvV25JSlJhdnVJdDZvV0xicEkyUDZVa0dyY1JpU0FwMUtOVTJWWTEvUG8wOStUZHlrc1c3ck5vajh5dmdzaEhXOFYwSnZmcFJ2ekxqSTdlNTU0MUpwVC9sQXUrellmaExmNmtYVmdrZUtWSTRFYkxmQWRvVHdyYzFQellUY0s4T2d3Iiwic2lnbmF0dXJlIjoiNWlCalNtc1JpWWg0MUV0TkVqTUFZRkE1aC91MDVJU3RTSHZSUXJUbEFnZnZkZ1JVT2NaUGI0OHNVSUtXTXMyc0dQYXJmUHU0OXBwZVdtaFV0UDlOQVE9PSJ9"
        let result = try session.inspect(responseCode: response, now: 1700000001)
        XCTAssertEqual(result.identityID, "36a9900ad2acddb5903c2974e3656f042cc524e85b7830e4d8fb006ec19303e1")
        XCTAssertEqual(result.confirmationCode, "4908D15F2DD47DE3")
        XCTAssertThrowsError(try session.inspect(responseCode: response, now: 1700000300))
    }
    func testRevocationVector() throws {
        let device = try Curve25519.Signing.PrivateKey(rawRepresentation: Data((0..<32).map { UInt8($0) }))
        let record = try PersonalIdentity.makeCredential(phrase, role: .kelvin, device: device)
        let revoke = try PersonalDeviceRevocation.sign(phrase: phrase, target: record.certificate, expectedIdentityID: record.certificate.identityID)
        XCTAssertTrue(revoke.revokes(record.certificate))
        XCTAssertEqual(revoke.signature.map { String(format: "%02x", $0) }.joined(), "d172a76d3c6058b0eca7d1311225f61ad7d6f42b1667f12a120d0d365575988a441fa4ad339f2b4db51a7da3e575ba4f0bed563183dc5676b54abec1cd569006")
        XCTAssertFalse(revoke.revokes(try PersonalIdentity.makeCredential(phrase, role: .kelvin).certificate))
        XCTAssertThrowsError(try PersonalDeviceRevocation.sign(phrase: phrase, target: record.certificate, expectedIdentityID: "wrong"))
    }
    func testWrongConfirmationDoesNotInstall() async throws {
        let session = try PersonalPairingSession()
        let preview = try session.inspect(responseCode: offer(session).code)
        do {
            _ = try await preview.install(confirmedCode: "not-the-code")
            XCTFail("must reject before accessing Keychain")
        } catch PersonalPairingError.mismatch {} catch { XCTFail("unexpected error: \(error)") }
    }
}
