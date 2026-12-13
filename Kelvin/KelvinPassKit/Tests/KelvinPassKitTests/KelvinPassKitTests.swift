import Foundation
import XCTest
@testable import KelvinPassKit

final class KelvinPassKitTests: XCTestCase {
    private let time: Int64 = 1_797_000_000_000
    private func header(recovery: Bool = false, length: Int = 31) throws -> KelvinPassHeader {
        try KelvinPassHeader(memoryKiB: 65_536, iterations: 3, parallelism: 1,
                             salt: Data(repeating: 0x11, count: 16), passwordNonce: Data(repeating: 0x22, count: 12),
                             payloadNonce: Data(repeating: 0x33, count: 12), recoveryNonce: recovery ? Data(repeating: 0x44, count: 12) : nil,
                             ciphertextLength: length)
    }
    // Synthetic framing fixtures. NOT real encrypted documents or real secrets.
    private func envelope(recovery: Bool = false) throws -> KelvinPassEnvelope {
        try KelvinPassEnvelope(header: header(recovery: recovery), passwordWrappedKey: Data(repeating: 0x55, count: 48),
                               recoveryWrappedKey: recovery ? Data(repeating: 0x66, count: 48) : nil,
                               ciphertext: Data(repeating: 0x88, count: 31), authenticationTag: Data(repeating: 0x99, count: 16))
    }
    private func doc() -> KelvinDocument {
        let root = KelvinCategory(title: "Работа 🔐")
        let child = KelvinCategory(parentID: root.id, title: "東京")
        let records = KelvinRecordKind.allCases.enumerated().map { i, kind in
            KelvinRecord(categoryID: i % 2 == 0 ? root.id : child.id, kind: kind, title: "Test \(i) — حساب", favorite: i == 0,
                         createdAtMilliseconds: time, updatedAtMilliseconds: time + 500,
                         fields: KelvinFieldKind.allCases.map { KelvinField(kind: $0, label: "Field \($0.rawValue)", value: "synthetic\nданные\u{0000}😀") })
        }
        return KelvinDocument(manifest: KelvinDocumentManifest(title: "Synthetic vault", createdAtMilliseconds: time), categories: [child, root], records: records)
    }
    private func assertError<T>(_ expected: KelvinPassError, _ operation: @autoclosure () throws -> T, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try operation(), file: file, line: line) { error in
            XCTAssertEqual(error as? KelvinPassError, expected, file: file, line: line)
        }
    }
    private func replacing(_ data: Data, at offset: Int, with bytes: [UInt8]) -> Data {
        var copy = data; copy.replaceSubrange(offset..<(offset + bytes.count), with: bytes); return copy
    }
    func testEnvelopeRoundTrip() throws {
        for recovery in [false, true] {
            let e = try envelope(recovery: recovery), bytes = try e.encoded()
            XCTAssertEqual(bytes.count, 31 + (recovery ? 200 : 140))
            XCTAssertEqual(try KelvinPassEnvelope.decode(bytes), e)
            XCTAssertEqual(try KelvinPassEnvelope.decode(bytes).encoded(), bytes)
        }
    }
    func testExactHeaderVector() throws {
        let h = try header()
        let hex = h.encodedHexForTest
        let expected = "4b454c56494e50415353010001010000000100000000000300010000" + String(repeating: "11", count: 16) + String(repeating: "22", count: 12) + String(repeating: "33", count: 12) + "000000000000001f"
        XCTAssertEqual(hex, expected)
        XCTAssertEqual(try h.encoded().count, KelvinPassHeader.fixedLength)
    }
    func testAssociatedDataBoundaries() throws {
        let e = try envelope(recovery: true), h = try e.header.encoded(), bytes = try e.encoded()
        XCTAssertEqual(try KelvinPassEnvelope.wrappingAAD(header: e.header, slot: .password), h + Data([1]))
        XCTAssertEqual(try KelvinPassEnvelope.wrappingAAD(header: e.header, slot: .recovery), h + Data([2]))
        XCTAssertEqual(try e.payloadAAD(), h + e.passwordWrappedKey + e.recoveryWrappedKey!)
        XCTAssertEqual(Data(bytes.prefix(184)), try e.payloadAAD())
        assertError(.invalidHeader, try KelvinPassEnvelope.wrappingAAD(header: header(), slot: .recovery))
    }
    func testAllEnvelopeTruncationsRejected() throws {
        let bytes = try envelope(recovery: true).encoded()
        for i in 0..<bytes.count { XCTAssertThrowsError(try KelvinPassEnvelope.decode(Data(bytes.prefix(i))), "offset \(i)") }
    }
    func testRejectUnknownHeaderParameters() throws {
        let bytes = try envelope().encoded()
        assertError(.invalidMagic, try KelvinPassEnvelope.decode(replacing(bytes, at: 0, with: [0])))
        assertError(.unsupportedVersion, try KelvinPassEnvelope.decode(replacing(bytes, at: 10, with: [2])))
        assertError(.unsupportedVersion, try KelvinPassEnvelope.decode(replacing(bytes, at: 11, with: [1])))
        assertError(.unsupportedAlgorithm, try KelvinPassEnvelope.decode(replacing(bytes, at: 12, with: [99])))
        assertError(.unsupportedAlgorithm, try KelvinPassEnvelope.decode(replacing(bytes, at: 13, with: [99])))
        assertError(.invalidHeader, try KelvinPassEnvelope.decode(replacing(bytes, at: 14, with: [0, 2])))
        assertError(.invalidHeader, try KelvinPassEnvelope.decode(replacing(bytes, at: 16, with: [255,255,255,255])))
        assertError(.invalidHeader, try KelvinPassEnvelope.decode(replacing(bytes, at: 20, with: [0,0,0,0])))
        assertError(.invalidHeader, try KelvinPassEnvelope.decode(replacing(bytes, at: 24, with: [0,0])))
        assertError(.invalidHeader, try KelvinPassEnvelope.decode(replacing(bytes, at: 26, with: [0,1])))
        assertError(.invalidHeader, try KelvinPassEnvelope.decode(replacing(bytes, at: 56, with: Array(repeating: 0x22, count: 12))))
    }
    func testRejectLengthManipulationAndTrailingBytes() throws {
        let bytes = try envelope().encoded()
        assertError(.invalidLength, try KelvinPassEnvelope.decode(replacing(bytes, at: 68, with: Array(repeating: 255, count: 8))))
        assertError(.invalidLength, try KelvinPassEnvelope.decode(replacing(bytes, at: 68, with: Array(repeating: 0, count: 8))))
        assertError(.truncated, try KelvinPassEnvelope.decode(replacing(bytes, at: 75, with: [32])))
        assertError(.trailingBytes, try KelvinPassEnvelope.decode(bytes + Data([0])))
    }
    func testEnvelopeRejectsInconsistentSlots() throws {
        let h = try header(recovery: true)
        assertError(.invalidLength, try KelvinPassEnvelope(header: h, passwordWrappedKey: Data(count: 48), ciphertext: Data(count: 31), authenticationTag: Data(count: 16)))
        assertError(.invalidLength, try KelvinPassEnvelope(header: header(), passwordWrappedKey: Data(count: 47), ciphertext: Data(count: 31), authenticationTag: Data(count: 16)))
    }
    func testRecognitionIndependentOfExtension() throws {
        let bytes = try envelope().encoded()
        XCTAssertTrue(KelvinPassFormat.recognizes(bytes)); XCTAssertEqual(KelvinPassFormat.fileExtension, "kelvinpass")
        XCTAssertFalse(KelvinPassFormat.recognizes(Data("{\"password\":\"fake\"}".utf8)))
        XCTAssertEqual(try KelvinPassRouter.classify(bytes), .currentEnvelope(try envelope()))
    }
    func testTamperIsNotAuthentication() throws {
        let e = try envelope(), bytes = try e.encoded()
        let mutated = replacing(bytes, at: bytes.count - 1, with: [0])
        // Deliberately documents security boundary: structural validation cannot verify GCM.
        XCTAssertNotEqual(try KelvinPassEnvelope.decode(mutated).authenticationTag, e.authenticationTag)
    }
    func testPayloadRoundTripAllRecordAndFieldTypes() throws {
        let d = doc(), bytes = try KelvinPayloadCodec.encodeForEncryption(d)
        XCTAssertEqual(try KelvinPayloadCodec.decodeAuthenticatedPayload(bytes), d)
        XCTAssertEqual(try KelvinPayloadCodec.encodeForEncryption(d), bytes)
    }
    func testEmptyDocument() throws {
        let d = KelvinDocument(manifest: doc().manifest, categories: [], records: [])
        XCTAssertEqual(try KelvinPayloadCodec.decodeAuthenticatedPayload(KelvinPayloadCodec.encodeForEncryption(d)), d)
    }
    func testEveryPayloadTruncationRejected() throws {
        let d = KelvinDocument(manifest: doc().manifest, categories: [], records: [])
        let bytes = try KelvinPayloadCodec.encodeForEncryption(d)
        for i in 0..<bytes.count { XCTAssertThrowsError(try KelvinPayloadCodec.decodeAuthenticatedPayload(Data(bytes.prefix(i))), "offset \(i)") }
    }
    func testRejectMalformedPayload() throws {
        let bytes = try KelvinPayloadCodec.encodeForEncryption(doc())
        assertError(.unsupportedPayloadVersion, try KelvinPayloadCodec.decodeAuthenticatedPayload(replacing(bytes, at: 0, with: [0,2])))
        assertError(.invalidUTF8, try KelvinPayloadCodec.decodeAuthenticatedPayload(replacing(bytes, at: 22, with: [0xff])))
        assertError(.limitExceeded, try KelvinPayloadCodec.decodeAuthenticatedPayload(replacing(bytes, at: 18, with: [255,255,255,255])))
        assertError(.trailingBytes, try KelvinPayloadCodec.decodeAuthenticatedPayload(bytes + Data([0])))
    }
    func testRejectDuplicateIDs() throws {
        let d = doc(), c = d.categories[0]
        assertError(.duplicateIdentifier, try KelvinDocument(manifest: d.manifest, categories: [c,c], records: []).validate())
        assertError(.duplicateIdentifier, try KelvinDocument(manifest: d.manifest, categories: d.categories, records: [d.records[0],d.records[0]]).validate())
    }
    func testRejectCyclesAndOrphans() throws {
        let d = doc(), a = UUID(), b = UUID()
        let cycle = [KelvinCategory(id: a, parentID: b, title: "A"), KelvinCategory(id: b, parentID: a, title: "B")]
        assertError(.cyclicCategory, try KelvinDocument(manifest: d.manifest, categories: cycle, records: []).validate())
        assertError(.missingReference, try KelvinDocument(manifest: d.manifest, categories: [KelvinCategory(parentID: a,title: "A")], records: []).validate())
        assertError(.missingReference, try KelvinDocument(manifest: d.manifest, categories: [], records: d.records).validate())
    }
    func testRejectExcessiveCategoryDepth() throws {
        var categories: [KelvinCategory] = []
        for _ in 0...KelvinPassLimits.maxCategoryDepth { categories.append(KelvinCategory(parentID: categories.last?.id, title: "Node")) }
        assertError(.limitExceeded, try KelvinDocument(manifest: doc().manifest, categories: categories, records: []).validate())
    }
    func testRejectInvalidDocumentValues() throws {
        let d = doc()
        let badTitle = KelvinDocumentManifest(title: " \n", createdAtMilliseconds: time)
        assertError(.invalidValue, try KelvinDocument(manifest: badTitle, categories: [], records: []).validate())
        let badTime = KelvinDocumentManifest(title: "Test", createdAtMilliseconds: -1)
        assertError(.invalidValue, try KelvinDocument(manifest: badTime, categories: [], records: []).validate())
        let record = KelvinRecord(kind: .note, title: "Note", createdAtMilliseconds: time, updatedAtMilliseconds: time - 1, fields: [KelvinField(kind: .text,label: "Note",value: "Synthetic")])
        assertError(.invalidValue, try KelvinDocument(manifest: d.manifest, categories: [], records: [record]).validate())
    }
    func testRejectOversizedFieldsAndSchema() throws {
        let d = doc()
        let field = KelvinField(kind: .text, label: "Large", value: String(repeating: "x", count: KelvinPassLimits.maxStringBytes + 1))
        let record = KelvinRecord(kind: .note, title: "Note", createdAtMilliseconds: time, updatedAtMilliseconds: time, fields: [field])
        assertError(.limitExceeded, try KelvinPayloadCodec.encodeForEncryption(KelvinDocument(manifest: d.manifest, categories: [], records: [record])))
        assertError(.limitExceeded, try KelvinDocument(manifest: d.manifest, categories: [], records: [], interfaceSchema: Data(count: KelvinPassLimits.maxSchemaBytes + 1)).validate())
    }
    func testRejectUnvalidatedInterfaceSchema() throws {
        let d = doc()
        assertError(.unsupportedInterfaceSchema, try KelvinPayloadCodec.encodeForEncryption(KelvinDocument(manifest: d.manifest, categories: [], records: [], interfaceSchema: Data([1]))))
        let empty = try KelvinPayloadCodec.encodeForEncryption(KelvinDocument(manifest: d.manifest, categories: [], records: []))
        assertError(.unsupportedInterfaceSchema, try KelvinPayloadCodec.decodeAuthenticatedPayload(Data(empty.dropLast(4)) + Data([0,0,0,1,1])))
    }
    func testNonZeroDataSliceIndex() throws {
        let bytes = try envelope().encoded(), prefixed = Data([9,9,9]) + bytes
        XCTAssertEqual(try KelvinPassEnvelope.decode(prefixed.dropFirst(3)), try envelope())
    }
    func testLegacyRoutingFailsClosed() throws {
        struct TestDecoder: KelvinLegacyPassDecoder {
            let result: KelvinDocument
            func recognizes(_ bytes: Data) -> Bool { true }
            func decodeAuthenticated(_ bytes: Data, password: String) throws -> KelvinDocument {
                guard password == "fixture-only" else { throw KelvinPassError.invalidValue }; return result
            }
        }
        let d = doc(), decoder = TestDecoder(result: d), bytes = Data("test-only-legacy".utf8)
        assertError(.unsupportedLegacyFormat, try KelvinPassRouter.classify(bytes))
        XCTAssertEqual(try KelvinPassRouter.classify(bytes, legacy: decoder), .legacyCandidate)
        XCTAssertEqual(try KelvinPassRouter.migrateLegacy(bytes, password: "fixture-only", using: decoder), d)
        assertError(.invalidValue, try KelvinPassRouter.migrateLegacy(bytes, password: "wrong", using: decoder))
        assertError(.truncated, try KelvinPassRouter.classify(KelvinPassHeader.magic, legacy: decoder))
        assertError(.unsupportedLegacyFormat, try KelvinPassRouter.migrateLegacy(envelope().encoded(), password: "fixture-only", using: decoder))
    }
    func testBoundedFileReadRegardlessOfExtension() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixture = try envelope(), bytes = try fixture.encoded()
        for ext in ["kelvinpass", "txt", "json", "zip"] {
            let file = root.appendingPathComponent("synthetic.\(ext)")
            try bytes.write(to: file)
            XCTAssertEqual(try KelvinPassFile.readEnvelope(from: file), fixture)
        }
        assertError(.invalidValue, try KelvinPassFile.readEnvelope(from: root))
        let large = root.appendingPathComponent("oversized.kelvinpass")
        XCTAssertTrue(FileManager.default.createFile(atPath: large.path, contents: nil))
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(KelvinPassLimits.maxEnvelopeBytes + 1)); try handle.close()
        assertError(.limitExceeded, try KelvinPassFile.readEnvelope(from: large))
    }
    func testDeterministicMalformedInputFuzz() throws {
        var state: UInt64 = 0xC0FFEE
        func byte() -> UInt8 { state = state &* 6364136223846793005 &+ 1; return UInt8(truncatingIfNeeded: state >> 32) }
        for i in 0..<1000 {
            let random = Data((0..<(i % 257)).map { _ in byte() })
            _ = try? KelvinPassEnvelope.decode(KelvinPassHeader.magic + random)
            _ = try? KelvinPayloadCodec.decodeAuthenticatedPayload(Data([0,1]) + random)
        }
    }
}
private extension KelvinPassHeader {
    var encodedHexForTest: String { (try! encoded()).map { String(format: "%02x", $0) }.joined() }
}
