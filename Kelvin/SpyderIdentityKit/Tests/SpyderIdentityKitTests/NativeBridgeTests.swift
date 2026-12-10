#if canImport(SpyderIdentityLightFFI)
import Foundation
import XCTest
import SpyderIdentityLightFFI

/// These tests execute the real Rust ABI on macOS, not a mock verifier.
final class NativeBridgeTests: XCTestCase {
    private func run(_ host: [String: Any], _ proof: [String: Any]) throws -> [String: Any] {
        let a = try JSONSerialization.data(withJSONObject: host)
        let b = try JSONSerialization.data(withJSONObject: proof)
        var output = Data(count: 128 * 1024)
        let n = a.withUnsafeBytes { x in b.withUnsafeBytes { y in output.withUnsafeMutableBytes { z in
            spyder_identitykit_verify_v1(x.bindMemory(to: UInt8.self).baseAddress, x.count,
                y.bindMemory(to: UInt8.self).baseAddress, y.count, z.bindMemory(to: UInt8.self).baseAddress, z.count)
        } } }
        guard n > 0, n <= output.count else { throw CocoaError(.coderInvalidValue) }
        output.count = n
        return try XCTUnwrap(JSONSerialization.jsonObject(with: output) as? [String: Any])
    }
    func testRealABIAndTamperedProof() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("LightNode/chain/test-vectors/messenger-light-v1.json"))
        let f = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let host: [String: Any] = ["anchor": try XCTUnwrap(f["anchor"]), "validators": try XCTUnwrap(f["validators"]), "local_checkpoint": NSNull(), "now_ms": 12, "max_age_ms": 5, "max_future_ms": 1, "min_height": 2, "query": NSNull()]
        let evidence = try XCTUnwrap(f["evidence"] as? [String])
        let valid = try run(host,["evidence":evidence,"snapshot":NSNull()])
        XCTAssertEqual(valid["ok"] as? Bool,true)
        XCTAssertEqual((valid["checkpoint"] as? [String: Any])?["height"] as? Int,2)
        XCTAssertEqual(valid["live_tip_proven"] as? Bool,false)
        let bad = try run(host,["evidence":Array(evidence.reversed()),"snapshot":NSNull()])
        XCTAssertEqual(bad["ok"] as? Bool,false); XCTAssertNil(bad["checkpoint"])
        let injected = try run(host,["evidence":evidence,"snapshot":NSNull(),"query":["kind":"device"]])
        XCTAssertEqual(injected["ok"] as? Bool,false); XCTAssertNil(injected["checkpoint"])
    }
}
#endif
