import Foundation
import XCTest
@testable import SpyderIdentityKit
final class WireTests: XCTestCase {
let id = "8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c"
let device = "ed4928c628d1c2c6eae90338905995612959273a5c63f93636c14614ac8737d1"
let ctl = "8139770ea87d175f56a35466c34c7ecccb8d8a91b4ee37a25df60f5b8fc9b394"
let genesis = "abababababababababababababababababababababababababababababababab"
func network(_ chain: String = "spider-names-devnet-1") throws -> IdentityNetwork { try IdentityNetwork(chainID: chain, genesis: genesis, validatorSetHash: genesis) }
func testOperation0() throws {
let p = try JSONDecoder().decode(IdentityOperation.self, from: Data(#"{"version":1,"chain_id":"spider-names-devnet-1","genesis_hash":"abababababababababababababababababababababababababababababababab","identity_id":"8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c","sequence":0,"valid_from":10,"valid_until":42,"author_key":"8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c","operation":{"kind":"identity_register","controller_key":"8139770ea87d175f56a35466c34c7ecccb8d8a91b4ee37a25df60f5b8fc9b394"}}"#.utf8))
let b = try p.setupBytes(network: network(), identity: id, device: device, controller: ctl, role: .wallet, requestedName: nil, height: 9)
XCTAssertEqual(IdentityWire.hex(b), "5350494445522f4944454e544954592f4f502f56310001000000157370696465722d6e616d65732d6465766e65742d31abababababababababababababababababababababababababababababababab8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c0000000000000000000000000000000a000000000000002a8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c018139770ea87d175f56a35466c34c7ecccb8d8a91b4ee37a25df60f5b8fc9b394")
XCTAssertEqual(IdentityWire.hex(IdentityOperation.proofBytes(b)), "5350494445522f4944454e544954592f4b45592d50524f4f462f563100000000c95350494445522f4944454e544954592f4f502f56310001000000157370696465722d6e616d65732d6465766e65742d31abababababababababababababababababababababababababababababababab8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c0000000000000000000000000000000a000000000000002a8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c018139770ea87d175f56a35466c34c7ecccb8d8a91b4ee37a25df60f5b8fc9b394")
}
func testOperation1() throws {
let p = try JSONDecoder().decode(IdentityOperation.self, from: Data(#"{"version":1,"chain_id":"spider-names-devnet-1","genesis_hash":"abababababababababababababababababababababababababababababababab","identity_id":"8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c","sequence":1,"valid_from":10,"valid_until":42,"author_key":"8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c","operation":{"kind":"device_enroll","device_key":"ed4928c628d1c2c6eae90338905995612959273a5c63f93636c14614ac8737d1","role":"wallet"}}"#.utf8))
let b = try p.setupBytes(network: network(), identity: id, device: device, controller: ctl, role: .wallet, requestedName: nil, height: 9)
XCTAssertEqual(IdentityWire.hex(b), "5350494445522f4944454e544954592f4f502f56310001000000157370696465722d6e616d65732d6465766e65742d31abababababababababababababababababababababababababababababababab8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c0000000000000001000000000000000a000000000000002a8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c02ed4928c628d1c2c6eae90338905995612959273a5c63f93636c14614ac8737d101")
XCTAssertEqual(IdentityWire.hex(IdentityOperation.proofBytes(b)), "5350494445522f4944454e544954592f4b45592d50524f4f462f563100000000ca5350494445522f4944454e544954592f4f502f56310001000000157370696465722d6e616d65732d6465766e65742d31abababababababababababababababababababababababababababababababab8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c0000000000000001000000000000000a000000000000002a8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c02ed4928c628d1c2c6eae90338905995612959273a5c63f93636c14614ac8737d101")
let k = try JSONDecoder().decode(IdentityOperation.self, from: Data(#"{"version":1,"chain_id":"spider-names-devnet-1","genesis_hash":"abababababababababababababababababababababababababababababababab","identity_id":"8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c","sequence":1,"valid_from":10,"valid_until":42,"author_key":"8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c","operation":{"kind":"device_enroll","device_key":"ed4928c628d1c2c6eae90338905995612959273a5c63f93636c14614ac8737d1","role":"kelvin"}}"#.utf8))
XCTAssertEqual(IdentityWire.hex(try k.setupBytes(network: network(), identity: id, device: device, controller: ctl, role: .kelvin, requestedName: nil, height: 9)), "5350494445522f4944454e544954592f4f502f56310001000000157370696465722d6e616d65732d6465766e65742d31abababababababababababababababababababababababababababababababab8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c0000000000000001000000000000000a000000000000002a8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c02ed4928c628d1c2c6eae90338905995612959273a5c63f93636c14614ac8737d102")
XCTAssertThrowsError(try k.setupBytes(network: network(), identity: id, device: device, controller: ctl, role: .wallet, requestedName: nil, height: 9))
}
func testOperation2() throws {
let p = try JSONDecoder().decode(IdentityOperation.self, from: Data(#"{"version":1,"chain_id":"spider-names-devnet-1","genesis_hash":"abababababababababababababababababababababababababababababababab","identity_id":"8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c","sequence":2,"valid_from":10,"valid_until":42,"author_key":"8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c","operation":{"kind":"name_claim","name":"asis"}}"#.utf8))
let b = try p.setupBytes(network: network(), identity: id, device: device, controller: ctl, role: .wallet, requestedName: "asis", height: 9)
XCTAssertEqual(IdentityWire.hex(b), "5350494445522f4944454e544954592f4f502f56310001000000157370696465722d6e616d65732d6465766e65742d31abababababababababababababababababababababababababababababababab8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c0000000000000002000000000000000a000000000000002a8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c060000000461736973")
XCTAssertEqual(IdentityWire.hex(IdentityOperation.proofBytes(b)), "5350494445522f4944454e544954592f4b45592d50524f4f462f563100000000b15350494445522f4944454e544954592f4f502f56310001000000157370696465722d6e616d65732d6465766e65742d31abababababababababababababababababababababababababababababababab8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c0000000000000002000000000000000a000000000000002a8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c060000000461736973")
}
func testChallengeVectorAndRejection() throws {
let n = try network("spider-identity-devnet-1")
let d = "ca93ac1705187071d67b83c7ff0efe8108e8ec4530575d7726879333dbdabe7c"
let c = IdentityChallenge(network: n, identity: id, device: d, role: .os, audience: "spyder-os", nonce: String(repeating: "07", count: 32), issuedAt: 100, expiresAt: 220, minimumHeight: 2)
XCTAssertEqual(IdentityWire.hex(try c.signingBytes(network: n, identity: id, device: d, role: .os, audience: "spyder-os", now: 101, verifiedHeight: 2)), "5350494445522f4944454e544954592f53455353494f4e2f563100000000187370696465722d6964656e746974792d6465766e65742d31abababababababababababababababababababababababababababababababab8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5cca93ac1705187071d67b83c7ff0efe8108e8ec4530575d7726879333dbdabe7c03000000097370796465722d6f730707070707070707070707070707070707070707070707070707070707070707000000000000006400000000000000dc0000000000000002")
XCTAssertThrowsError(try c.signingBytes(network: n, identity: id, device: d, role: .kelvin, audience: "spyder-os", now: 101, verifiedHeight: 2))
XCTAssertThrowsError(try c.signingBytes(network: n, identity: id, device: d, role: .os, audience: "kelvin", now: 101, verifiedHeight: 2))
XCTAssertThrowsError(try c.signingBytes(network: n, identity: id, device: d, role: .os, audience: "spyder-os", now: 220, verifiedHeight: 2))
XCTAssertThrowsError(try c.signingBytes(network: n, identity: id, device: d, role: .os, audience: "spyder-os", now: 101, verifiedHeight: 1))
}
func testNames() throws {
XCTAssertEqual(try IdentityWire.label(" Asis.SPYDER "), "asis")
for bad in ["admin.spyder", "ab", "-abc", "abc-", "xn--abc", "аsis", "a.b", "abc.spyder.spyder"] { XCTAssertThrowsError(try IdentityWire.label(bad)) }
}
func testFreshness() throws {
try checkFresh(timestamp: 1000, maxAge: 2000, maxFuture: 0, now: Date(timeIntervalSince1970: 2))
XCTAssertThrowsError(try checkFresh(timestamp: 1000, maxAge: 2000, maxFuture: 0, now: Date(timeIntervalSince1970: 4)))
XCTAssertThrowsError(try checkFresh(timestamp: 4000, maxAge: 2000, maxFuture: 0, now: Date(timeIntervalSince1970: 2)))
}
}
