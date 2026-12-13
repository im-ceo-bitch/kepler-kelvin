import Foundation
import XCTest
@testable import KelvinPassKit

final class DocumentSessionTests: XCTestCase {
    func testFreshSessionRequiresAuthentication() throws {
        var s = KelvinDocumentSession()
        XCTAssertFalse(s.permits(s.generation, now: 0))
        let a = try XCTUnwrap(s.begin())
        XCTAssertNil(s.begin())
        XCTAssertFalse(s.permits(a, now: 10))
        XCTAssertTrue(s.complete(a, now: 10))
        XCTAssertTrue(s.permits(a, now: 309.999))
        XCTAssertFalse(s.permits(a, now: 310))
        XCTAssertFalse(s.complete(a, now: 310))
    }
    func testCancelInvalidatesPendingUnlock() throws {
        var s = KelvinDocumentSession()
        let old = try XCTUnwrap(s.begin()); s.lock()
        let new = try XCTUnwrap(s.begin())
        XCTAssertNotEqual(old, new)
        XCTAssertFalse(s.complete(old, now: 1))
        XCTAssertTrue(s.complete(new, now: 2))
        XCTAssertFalse(s.permits(old, now: 3)); XCTAssertTrue(s.permits(new, now: 3))
    }
    func testLockRevokesAccess() throws {
        var s = KelvinDocumentSession(); let a = try XCTUnwrap(s.begin())
        XCTAssertTrue(s.complete(a, now: 1)); s.lock()
        XCTAssertEqual(s.status, .locked); XCTAssertFalse(s.permits(a, now: 2))
        XCTAssertFalse(s.complete(a, now: 2))
    }
    func testInvalidClockFailsClosed() throws {
        var s = KelvinDocumentSession(); let a = try XCTUnwrap(s.begin())
        XCTAssertFalse(s.complete(a, now: .nan)); XCTAssertFalse(s.complete(a, now: -1))
        XCTAssertFalse(s.complete(a, now: .greatestFiniteMagnitude)); XCTAssertEqual(s.status, .unlocking)
        XCTAssertTrue(s.complete(a, now: 100))
        XCTAssertFalse(s.permits(a, now: 99)); XCTAssertFalse(s.permits(a, now: .infinity))
    }
    func testSelectionRejectsForeignIDsAndPreservesOrder() {
        let a = UUID(), b = UUID(), c = UUID(), foreign = UUID()
        var s = KelvinDocumentSelection(recordOrder: [a,b,c,a])
        s.toggle(c); s.toggle(a); s.toggle(foreign)
        XCTAssertEqual(s.orderedIDs, [a,c]); XCTAssertEqual(s.ids.count, 2)
        s.toggle(a); XCTAssertEqual(s.orderedIDs, [c])
        s.selectAll(); XCTAssertEqual(s.orderedIDs, [a,b,c])
        s.clear(); XCTAssertTrue(s.ids.isEmpty); XCTAssertTrue(s.orderedIDs.isEmpty)
    }
    func testEmptySelection() {
        var s = KelvinDocumentSelection(recordOrder: [])
        s.selectAll(); s.toggle(UUID()); XCTAssertTrue(s.orderedIDs.isEmpty)
    }
    func testEncryptedPresentationSelectionAndRevocation() throws {
        let record = KelvinRecord(kind: .account, title: "Synthetic account", createdAtMilliseconds: 1, updatedAtMilliseconds: 1,
            fields: [KelvinField(kind: .password, label: "Password", value: "synthetic-secret-not-real")])
        let document = KelvinDocument(manifest: .init(title: "Synthetic vault", createdAtMilliseconds: 1), categories: [], records: [record])
        let bytes = try KelvinPassSecurityEngine.seal(document, password: "synthetic-password-only")
        var session = KelvinDocumentSession(); let attempt = try XCTUnwrap(session.begin())
        XCTAssertThrowsError(try KelvinPassSecurityEngine.openForRendering(bytes, password: "invalid-password"))
        XCTAssertFalse(session.permits(attempt, now: 1))
        let authenticated = try KelvinPassSecurityEngine.openForRendering(bytes, password: "synthetic-password-only")
        let presentation = try KelvinDocumentPresentation(authenticated)
        XCTAssertTrue(session.complete(attempt, now: 2))
        var selection = KelvinDocumentSelection(recordOrder: presentation.recordOrder)
        selection.selectAll(); XCTAssertEqual(selection.orderedIDs, [record.id])
        XCTAssertTrue(presentation.search("synthetic-secret-not-real").isEmpty)
        session.lock(); selection.clear()
        XCTAssertFalse(session.permits(attempt, now: 3)); XCTAssertTrue(selection.orderedIDs.isEmpty)
    }
}
