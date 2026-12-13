import Foundation
import XCTest
@testable import KelvinPassKit

final class InterfaceSchemaTests: XCTestCase {
    private let password = "synthetic-password-only"
    private func fixture() -> KelvinDocument {
        let a = KelvinCategory(title: "Work")
        let b = KelvinCategory(parentID: a.id, title: "Équipe")
        let c = KelvinCategory(parentID: b.id, title: "東京")
        func row(_ title: String, _ kind: KelvinRecordKind, _ cat: UUID?, _ favorite: Bool = false, _ time: Int64 = 1) -> KelvinRecord {
            KelvinRecord(categoryID: cat, kind: kind, title: title, favorite: favorite, createdAtMilliseconds: 0, updatedAtMilliseconds: time,
                         fields: [KelvinField(kind: .customSecret, label: "API label", value: "private-secret-value-marker")])
        }
        return KelvinDocument(manifest: KelvinDocumentManifest(title: "Private document", createdAtMilliseconds: 0), categories: [c, b, a], records: [
            row("Zulu", .account, a.id, true, 8), row("Alpha", .account, b.id, false, 5), row("Bravo", .digitalKey, c.id, true, 10),
            row("Charlie", .note, a.id, false, 3), row("Delta", .note, nil, false, 4), row("Alpha", .account, nil, false, 5)
        ])
    }
    private func custom(_ d: KelvinDocument) -> KelvinInterfaceSchema {
        KelvinInterfaceSchema(header: .compact, showCounts: false, sections: [
            KelvinInterfaceSection(source: .record(d.records[0].id), title: "Pinned record", layout: .grid),
            KelvinInterfaceSection(source: .favorites, sort: .newest),
            KelvinInterfaceSection(source: .category(d.categories[2].id, includeDescendants: true), title: "private-layout-label-marker", layout: .grid, sort: .title),
            KelvinInterfaceSection(source: .kind(.account)), KelvinInterfaceSection(source: .remaining)
        ])
    }
    func testExactSchemaWireVector() throws {
        let schema = KelvinInterfaceSchema(header: .compact, showCounts: false, sections: [KelvinInterfaceSection(source: .kind(.note), title: "A", layout: .grid, sort: .newest), KelvinInterfaceSection(source: .remaining)])
        let expected = Data([0x4b,0x55,0x49,0,0,1,1,0,0,0,0,2,1,2,1,2,1,0,0,0,1,65,0,0,0,0])
        XCTAssertEqual(try schema.encoded(), expected)
        XCTAssertEqual(try KelvinInterfaceSchema.decode(expected), schema)
    }
    func testAllSelectorsRoundTripAndSlice() throws {
        let d = fixture(), schema = custom(d), data = try schema.encoded()
        XCTAssertEqual(try KelvinInterfaceSchema.decode(data), schema)
        let prefixed = Data([0xAA]) + data
        XCTAssertEqual(try KelvinInterfaceSchema.decode(prefixed.dropFirst()), schema)
    }
    func testEveryNonemptyTruncationRejected() throws {
        let data = try custom(fixture()).encoded()
        for i in 1..<data.count { XCTAssertThrowsError(try KelvinInterfaceSchema.decode(Data(data.prefix(i))), "offset \(i)") }
        XCTAssertEqual(try KelvinInterfaceSchema.decode(Data()), .standard)
    }
    func testUnknownWireValuesAndTrailingBytesRejected() throws {
        let bytes = try KelvinInterfaceSchema(sections: [KelvinInterfaceSection(source: .remaining)]).encoded()
        for offset in [0, 4, 5, 6, 7, 12, 13, 14, 15] {
            var bad = bytes; bad[offset] = 255
            XCTAssertThrowsError(try KelvinInterfaceSchema.decode(bad), "offset \(offset)")
        }
        var count = bytes; count[8] = 255
        XCTAssertThrowsError(try KelvinInterfaceSchema.decode(count))
        XCTAssertThrowsError(try KelvinInterfaceSchema.decode(bytes + Data([0])))
    }
    func testMalformedUTF8AndLabelLength() throws {
        let bytes = try KelvinInterfaceSchema(sections: [KelvinInterfaceSection(source: .remaining, title: "A")]).encoded()
        var bad = bytes; bad[bad.count - 1] = 0xff
        XCTAssertThrowsError(try KelvinInterfaceSchema.decode(bad))
        var length = bytes; length[16] = 0xff
        XCTAssertThrowsError(try KelvinInterfaceSchema.decode(length))
    }
    func testSchemaStructuralConstraints() throws {
        let invalid: [[KelvinInterfaceSection]] = [[], [.init(source: .favorites)], [.init(source: .remaining), .init(source: .favorites)], [.init(source: .remaining), .init(source: .remaining)], [.init(source: .favorites), .init(source: .favorites), .init(source: .remaining)]]
        for sections in invalid { XCTAssertThrowsError(try KelvinInterfaceSchema(sections: sections).encoded()) }
        for label in [" ", "line\nbreak", "bad\u{202E}text", "\u{0000}", String(repeating: "😀", count: 65)] {
            XCTAssertThrowsError(try KelvinInterfaceSchema(sections: [.init(source: .remaining, title: label)]).encoded())
        }
        let sections = (0..<127).map { _ in KelvinInterfaceSection(source: .record(UUID())) } + [.init(source: .remaining)]
        XCTAssertNoThrow(try KelvinInterfaceSchema(sections: sections).encoded())
        XCTAssertThrowsError(try KelvinInterfaceSchema(sections: [.init(source: .favorites)] + sections).encoded())
    }
    func testMissingAndWrongTypeReferencesRejected() throws {
        let d = fixture()
        for source in [KelvinSectionSource.category(UUID(), includeDescendants: true), .record(UUID()), .category(d.records[0].id, includeDescendants: false), .record(d.categories[0].id)] {
            let schema = KelvinInterfaceSchema(sections: [.init(source: source), .init(source: .remaining)])
            XCTAssertThrowsError(try d.withInterface(schema)) { XCTAssertEqual($0 as? KelvinPassError, .missingReference) }
        }
    }
    func testAuthenticatedRoundTripAndEncryptedLayout() throws {
        let base = fixture(), schema = custom(base), d = try base.withInterface(schema), recovery = try KelvinPassSecurityEngine.generateRecoveryKey()
        let file = try KelvinPassSecurityEngine.seal(d, password: password, recoveryKey: recovery)
        XCTAssertNil(file.range(of: Data("private-layout-label-marker".utf8)))
        XCTAssertNil(file.range(of: Data("private-secret-value-marker".utf8)))
        XCTAssertNil(file.range(of: Data("Pinned record".utf8)))
        let opened = try KelvinPassSecurityEngine.openForRendering(file, password: password)
        let restored = try KelvinPassSecurityEngine.recoverForRendering(file, recoveryKey: recovery)
        XCTAssertEqual(opened.document, d); XCTAssertEqual(restored.document, d)
        XCTAssertEqual(try KelvinDocumentPresentation(opened).schema, schema)
        XCTAssertThrowsError(try KelvinPassSecurityEngine.openForRendering(file, password: "incorrect"))
        var tampered = file; tampered[tampered.count - 17] ^= 1
        XCTAssertThrowsError(try KelvinPassSecurityEngine.openForRendering(tampered, password: password))
        XCTAssertThrowsError(try KelvinPassSecurityEngine.recoverForRendering(tampered, recoveryKey: recovery))
    }
    func testLegacyEmptySchemaUsesStandardAndRetainsBytes() throws {
        let d = fixture(), file = try KelvinPassSecurityEngine.seal(d, password: password)
        let opened = try KelvinPassSecurityEngine.openForRendering(file, password: password)
        XCTAssertTrue(opened.document.interfaceSchema.isEmpty)
        let p = try KelvinDocumentPresentation(opened)
        XCTAssertEqual(p.schema, .standard)
        XCTAssertEqual(p.recordOrder, d.records.map(\.id))
        XCTAssertEqual(Set(p.sections.flatMap(\.recordIDs)), Set(p.recordOrder))
    }
    func testFirstMatchPartitionNoHiddenOrDuplicatedRecords() throws {
        let d = fixture(), p = try KelvinDocumentPresentation(validatedDocument: d.withInterface(custom(d)))
        XCTAssertEqual(p.sections.map(\.recordIDs), [[d.records[0].id], [d.records[2].id], [d.records[1].id, d.records[3].id], [d.records[5].id], [d.records[4].id]])
        let all = p.sections.flatMap(\.recordIDs)
        XCTAssertEqual(all.count, Set(all).count); XCTAssertEqual(Set(all), Set(d.records.map(\.id)))
    }
    func testExactAndDescendantSelectorsAndCategoryTree() throws {
        let d = fixture(), root = d.categories[2], child = d.categories[1], grandchild = d.categories[0]
        let schema = KelvinInterfaceSchema(sections: [.init(source: .category(root.id, includeDescendants: false)), .init(source: .category(root.id, includeDescendants: true)), .init(source: .remaining)])
        let p = try KelvinDocumentPresentation(validatedDocument: d.withInterface(schema))
        XCTAssertEqual(p.sections[0].recordIDs, [d.records[0].id,d.records[3].id])
        XCTAssertEqual(p.sections[1].recordIDs, [d.records[1].id,d.records[2].id])
        XCTAssertEqual(p.childCategories(of: nil), [root.id]); XCTAssertEqual(p.childCategories(of: root.id), [child.id]); XCTAssertEqual(p.childCategories(of: child.id), [grandchild.id])
        XCTAssertEqual(p.records(in: nil), [d.records[4].id,d.records[5].id])
        XCTAssertEqual(p.records(in: grandchild.id), [d.records[2].id])
    }
    func testStableSortingAndOriginalOrder() throws {
        let d = fixture()
        for sort in KelvinSectionSort.allCases {
            let p = try KelvinDocumentPresentation(validatedDocument: d.withInterface(.init(sections: [.init(source: .remaining, sort: sort)])))
            let indices: [Int]
            switch sort { case .documentOrder: indices = [0,1,2,3,4,5]; case .title: indices = [1,5,2,3,4,0]; case .newest: indices = [2,0,1,5,4,3] }
            XCTAssertEqual(p.sections[0].recordIDs, indices.map { d.records[$0].id })
            XCTAssertEqual(p.recordOrder, d.records.map(\.id))
        }
    }
    func testLocalSearchIgnoresAllValues() throws {
        let d = fixture(), p = try KelvinDocumentPresentation(validatedDocument: d)
        XCTAssertEqual(p.search("ALPHA"), [d.records[1].id, d.records[5].id])
        XCTAssertEqual(p.search("equipe"), [d.records[1].id])
        XCTAssertEqual(p.search("東京"), [d.records[2].id])
        XCTAssertEqual(p.search("API label"), d.records.map(\.id))
        XCTAssertTrue(p.search("private-secret-value-marker").isEmpty)
        XCTAssertTrue(p.search("  ").isEmpty)
        XCTAssertLessThanOrEqual(KelvinDocumentPresentation.boundedSearchQuery(String(repeating: "😀", count: 600)).utf8.count, 1024)
        XCTAssertLessThanOrEqual(KelvinDocumentPresentation.boundedSearchQuery(String(repeating: "a", count: 2000)).count, 256)
    }
    func testEmptyDocumentPresentation() throws {
        let d = KelvinDocument(manifest: .init(title: "Empty", createdAtMilliseconds: 0), categories: [], records: [])
        let p = try KelvinDocumentPresentation(validatedDocument: d)
        XCTAssertTrue(p.recordOrder.isEmpty); XCTAssertTrue(p.sections.allSatisfy { $0.recordIDs.isEmpty }); XCTAssertTrue(p.search("anything").isEmpty)
    }
    func testDeterministicSchemaFuzz() throws {
        var state: UInt64 = 0xC0FFEE
        func byte() -> UInt8 { state = state &* 6364136223846793005 &+ 1; return UInt8(truncatingIfNeeded: state >> 32) }
        for i in 0..<1500 {
            let bytes = Data([0x4b,0x55,0x49,0,0,1]) + Data((0..<(i % 256)).map { _ in byte() })
            if let decoded = try? KelvinInterfaceSchema.decode(bytes) { XCTAssertEqual(try decoded.encoded(), bytes) }
        }
        let original = try custom(fixture()).encoded()
        for i in original.indices {
            var bytes = original; bytes[i] ^= 0xff
            if let decoded = try? KelvinInterfaceSchema.decode(bytes) { XCTAssertEqual(try decoded.encoded(), bytes) }
        }
    }
    func testMaximumRecordCountPartition() throws {
        let r = (0..<KelvinPassLimits.maxRecords).map { i in
            KelvinRecord(kind: .account, title: "Synthetic \(i)", createdAtMilliseconds: 0, updatedAtMilliseconds: Int64(i), fields: [.init(kind: .password, label: "Field", value: "synthetic")])
        }
        let d = KelvinDocument(manifest: .init(title: "Scale fixture", createdAtMilliseconds: 0), categories: [], records: r)
        let schema = KelvinInterfaceSchema(sections: [.init(source: .kind(.account), sort: .newest), .init(source: .remaining)])
        let p = try KelvinDocumentPresentation(validatedDocument: d.withInterface(schema))
        XCTAssertEqual(p.sections[0].recordIDs, r.reversed().map(\.id)); XCTAssertTrue(p.sections[1].recordIDs.isEmpty)
        XCTAssertEqual(p.search("Synthetic 49999"), [r[49999].id])
    }
    func testRendererLocalizationsComplete() throws {
        let languages = ["en","ru","uz","ar","de","es","fr","hi","id","it","ja","ko","pt-BR","tr","uk"]
        for language in languages {
            let words = KelvinRendererWords(locale: Locale(identifier: language))
            for key in KelvinRendererWords.keys { XCTAssertNotEqual(words[key], key, "\(language): \(key)"); XCTAssertFalse(words[key].isEmpty) }
        }
        XCTAssertEqual(KelvinRendererWords(locale: Locale(identifier: "ru_RU"))["lock"], "Заблокировать")
        XCTAssertEqual(KelvinRendererWords(locale: Locale(identifier: "pt_BR"))["lock"], "Bloquear")
        XCTAssertEqual(KelvinRendererWords(locale: Locale(identifier: "xx"))["lock"], "Lock")
    }
}
#if canImport(SwiftUI)
import SwiftUI
final class AppleRendererSmokeTests: XCTestCase {
    @MainActor func testRendererConstructsFromAuthenticatedPresentation() throws {
        let document = KelvinDocument(manifest: .init(title: "Synthetic Apple fixture", createdAtMilliseconds: 0), categories: [], records: [])
        let file = try KelvinPassSecurityEngine.seal(document.withInterface(.standard), password: "synthetic-apple-password")
        let p = try KelvinDocumentPresentation(KelvinPassSecurityEngine.openForRendering(file, password: "synthetic-apple-password"))
        let view = KelvinNativeRenderer(presentation: p, onLock: {})
        _ = view.body // Apple SDK compile/construction smoke test, not a device interaction test.
    }
}
#endif
