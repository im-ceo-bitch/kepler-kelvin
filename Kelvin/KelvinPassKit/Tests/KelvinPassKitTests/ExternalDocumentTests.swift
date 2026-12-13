import Foundation
import XCTest
@testable import KelvinPassKit

final class ExternalDocumentTests: XCTestCase {
    private func fixture() throws -> Data {
        let doc = KelvinDocument(manifest: .init(title: "synthetic", createdAtMilliseconds: 1), categories: [], records: [.init(kind: .note, title: "Example", createdAtMilliseconds: 1, updatedAtMilliseconds: 1, fields: [.init(kind: .text, label: "Note", value: "synthetic-marker")])])
        return try KelvinPassSecurityEngine.seal(doc, password: "synthetic-password-01")
    }
    func testExternalHandoffPreservesCiphertextAndNormalizesExtension() throws {
        let bytes = try fixture()
        for ext in ["kelvinpass", "txt", "json", "zip"] {
            let request = try KelvinExternalPass(filename: "Example.\(ext)", bytes: bytes)
            XCTAssertEqual(request.filename, "Example.kelvinpass")
            XCTAssertEqual(request.bytes, bytes)
            XCTAssertNil(request.bytes.range(of: Data("synthetic-marker".utf8)))
        }
    }
    func testRejectsInvalidAndTruncatedFiles() throws {
        XCTAssertThrowsError(try KelvinExternalPass(filename: "fake.kelvinpass", bytes: Data("plain text".utf8)))
        let bytes = try fixture()
        XCTAssertThrowsError(try KelvinExternalPass(filename: "fake.kelvinpass", bytes: Data(bytes.dropLast())))
        XCTAssertThrowsError(try KelvinExternalPass(filename: "fake.kelvinpass", bytes: Data()))
    }
    func testUnsafeFilenameRejected() throws {
        let bytes = try fixture()
        for name in ["../a.kelvinpass", "a\\b.kelvinpass", "a\u{202e}.kelvinpass", ".hidden.kelvinpass"] {
            XCTAssertThrowsError(try KelvinExternalPass(filename: name, bytes: bytes))
        }
    }
    func testStructuralHandoffIsNotAuthentication() throws {
        var bytes = try fixture()
        bytes[bytes.count - 1] ^= 1
        let request = try KelvinExternalPass(filename: "tampered.kelvinpass", bytes: bytes)
        XCTAssertThrowsError(try KelvinPassSecurityEngine.open(request.bytes, password: "synthetic-password-01"))
    }
}
