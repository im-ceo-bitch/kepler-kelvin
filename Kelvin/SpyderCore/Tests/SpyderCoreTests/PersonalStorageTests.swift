import XCTest
@testable import SpyderCore
final class PersonalStorageTests: XCTestCase {
    let phrase = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon art"
    let identity = "36a9900ad2acddb5903c2974e3656f042cc524e85b7830e4d8fb006ec19303e1"
    func testIndependentPythonVector() throws {
        let root = try PersonalStorageRoot(phrase: phrase, expectedIdentity: identity, domain: .vault)
        XCTAssertEqual(root.locator, "0bedb15c7ca80471339420daeeeafbdb10872b4959cc3b42d502b5af3a8acffe")
        let hex = "535050320bedb15c7ca80471339420daeeeafbdb10872b4959cc3b42d502b5af3a8acffe00000000000000010000000000000000000000000000000000000000000000000000000000000000000102030405060708090a0b0cea6de346d09d3b50da54d983c4c3867d7b9db7dd1e08f3b7dfb6b292ce0184b2d92155987469b9aca20c18050f8f1d0c0d0e0f1011121314151617cb8e10bc1a04dc23424824bcf2ab52822677cd9e970457c5fac6bc99a886cd84ed87c6053f99e1bca7e1241d57a5b0c02443e85fb27e3e7f5f88236e0e41b3ea20d340767151e3707dd5a0a1a8edb772a0cb8e171de3799f55149e4d398bb9e6c834f185786260022c05"
        var wire = Data(); var i = hex.startIndex
        while i < hex.endIndex { let end = hex.index(i, offsetBy: 2); wire.append(try XCTUnwrap(UInt8(hex[i..<end], radix: 16))); i = end }
        let first = try root.verify(wire)
        XCTAssertEqual(try root.open(first), Data("Spyder public test payload".utf8))
        let next = try root.seal(Data("next".utf8), after: first)
        XCTAssertEqual(next.sequence, 2); XCTAssertEqual(next.previous, first.digest)
        XCTAssertEqual(try root.open(next), Data("next".utf8))
        let memory = try PersonalStorageRoot(phrase: phrase, expectedIdentity: identity, domain: .memory)
        XCTAssertNotEqual(memory.locator, root.locator); XCTAssertThrowsError(try memory.verify(wire))
        wire[wire.count - 1] ^= 1; XCTAssertThrowsError(try root.verify(wire))
        XCTAssertThrowsError(try PersonalStorageRoot(phrase: phrase, expectedIdentity: "wrong", domain: .vault))
    }
    func testCheckpointRejectsRollbackAndFork() throws {
        let root = try PersonalStorageRoot(phrase: phrase, expectedIdentity: identity, domain: .vault)
        let a = try root.seal(Data("a".utf8), after: nil)
        let b = try root.seal(Data("b".utf8), after: a)
        let fork = try root.seal(Data("fork".utf8), after: a)
        let next = try root.seal(Data("next".utf8), after: b)
        let wrongNext = try root.seal(Data("wrong".utf8), after: fork)
        let checkpoint = PersonalStorageCheckpoint(head: b)
        XCTAssertThrowsError(try checkpoint.validate(nil))
        XCTAssertThrowsError(try checkpoint.validate(a))
        XCTAssertThrowsError(try checkpoint.validate(fork))
        XCTAssertThrowsError(try checkpoint.validate(wrongNext))
        XCTAssertNoThrow(try checkpoint.validate(b))
        XCTAssertNoThrow(try checkpoint.validate(next))
    }
    func testVaultValidation() throws {
        let entry = try PersonalVaultEntry(title: "Test", login: "test", secret: "fake")
        let bytes = try PersonalVaultEntry.encode([entry]); XCTAssertEqual(try PersonalVaultEntry.decode(bytes), [entry])
        XCTAssertThrowsError(try PersonalVaultEntry.encode([entry,entry]))
        XCTAssertThrowsError(try PersonalVaultEntry(title: "", login: "", secret: ""))
    }
    func testReplicaConfiguration() throws {
        XCTAssertThrowsError(try PersonalStorageClient(origins: ["https://a.example", "https://a.example:444", "https://b.example"]))
        XCTAssertThrowsError(try PersonalStorageClient(origins: ["http://a.example", "https://b.example", "https://c.example"]))
    }
}
