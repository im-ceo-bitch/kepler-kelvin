import Foundation
import XCTest
@testable import KelvinPassKit

final class VaultProjectionTests: XCTestCase {
    private let date = Date(timeIntervalSince1970: 1234.567)
    func testNativeCardKindsAndFields() throws {
        for (source, target, field): (KelvinVaultProjection.SourceKind, KelvinRecordKind, KelvinFieldKind) in [(.password, .account, .password), (.secureNote, .note, .text), (.accessKey, .digitalKey, .secretKey)] {
            let id = UUID()
            let record = try KelvinVaultProjection.record(id: id, kind: source, title: "Example", username: "demo", secret: "synthetic-secret", custom: nil, service: "Service", project: "Project", purpose: "Purpose", createdAt: date)
            XCTAssertEqual(record.id, id); XCTAssertEqual(record.kind, target)
            XCTAssertEqual(record.fields.map(\.value), ["demo", "Service", "Project", "Purpose", "synthetic-secret"])
            XCTAssertEqual(record.fields.last?.kind, field)
            XCTAssertEqual(record.createdAtMilliseconds, 1234567)
        }
    }
    func testCustomFieldsNeverReclassifiedAsPublic() throws {
        let custom = [KelvinVaultProjection.SourceField(label: "Username", value: "secret-value"), .init(label: "Website", value: "another-secret")]
        let record = try KelvinVaultProjection.record(id: UUID(), kind: .accessKey, title: "Custom", username: "", secret: "secret-value", custom: custom, service: nil, project: nil, purpose: nil, createdAt: date)
        XCTAssertEqual(record.fields.map(\.label), ["Username", "Website"])
        XCTAssertTrue(record.fields.allSatisfy { $0.kind == .customSecret && $0.kind.isSecret })
        XCTAssertThrowsError(try KelvinVaultProjection.record(id: UUID(), kind: .accessKey, title: "Custom", username: "", secret: "different", custom: custom, service: nil, project: nil, purpose: nil, createdAt: date))
    }
    func testSafeFilenameAndClaims() throws {
        XCTAssertEqual(try KelvinVaultProjection.filename("Example.KELVINPASS"), "Example.kelvinpass")
        XCTAssertEqual(try KelvinVaultProjection.filename("Работа"), "Работа.kelvinpass")
        for input in ["", ".", "..", ".hidden", "../test", "a/b", "a\\b", "a:b", "a\u{202e}b", "a\nname", String(repeating: "x", count: 256)] { XCTAssertThrowsError(try KelvinVaultProjection.filename(input), input) }
        XCTAssertTrue(KelvinVaultProjection.claims(name: "test.KELVINPASS", mediaType: "application/octet-stream"))
        XCTAssertTrue(KelvinVaultProjection.claims(name: "test.txt", mediaType: KelvinVaultProjection.mimeType))
        XCTAssertFalse(KelvinVaultProjection.claims(name: "test.pass", mediaType: "application/octet-stream"))
        XCTAssertFalse(KelvinVaultProjection.claims(KelvinLegacyArchive.magic))
        XCTAssertFalse(KelvinVaultProjection.claims(Data("plain text".utf8)))
    }
    func testEncryptedSelectionRoundTripAndKUI() throws {
        let chosen = try KelvinVaultProjection.record(id: UUID(), kind: .password, title: "selected-card-marker", username: "demo", secret: "selected-secret-marker", custom: nil, service: "service-marker", project: nil, purpose: nil, createdAt: date)
        let doc = try KelvinVaultProjection.document(title: "private-title-marker", records: [chosen], createdAt: date)
        let bytes = try KelvinPassSecurityEngine.seal(doc, password: "synthetic-password-only")
        XCTAssertTrue(KelvinVaultProjection.claims(bytes))
        for marker in ["selected-card-marker", "selected-secret-marker", "service-marker", "private-title-marker"] { XCTAssertNil(bytes.range(of: Data(marker.utf8))) }
        let unlocked = try KelvinPassSecurityEngine.openForRendering(bytes, password: "synthetic-password-only")
        XCTAssertEqual(unlocked.document, doc)
        XCTAssertEqual(try KelvinDocumentPresentation(unlocked).recordOrder, [chosen.id])
        XCTAssertThrowsError(try KelvinPassSecurityEngine.open(bytes, password: "incorrect-password"))
    }
    func testRejectsEmptyAndInvalidDates() throws {
        XCTAssertThrowsError(try KelvinVaultProjection.document(title: "Empty", records: []))
        XCTAssertThrowsError(try KelvinVaultProjection.milliseconds(Date(timeIntervalSince1970: -1)))
        XCTAssertThrowsError(try KelvinVaultProjection.milliseconds(Date(timeIntervalSince1970: .infinity)))
    }
}
