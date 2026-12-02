import XCTest
@testable import DesktopCore

final class ProtocolTests: XCTestCase {
    let token=String(repeating:"a",count:64)
    func testSecureOriginAndPath() throws {
        let pairing=try XCTUnwrap(Pairing(origin:"https://studio.example.test:8443",token:token))
        XCTAssertEqual(pairing.originHeader,"https://studio.example.test:8443")
        XCTAssertEqual(pairing.origin.appendingPathComponent("api/desktop").path,"/api/desktop")
        XCTAssertTrue(pairing.rootDocument(URL(string:"https://studio.example.test:8443/")!))
        for url in ["https://studio.example.test/","https://other.test:8443/","http://studio.example.test:8443/","https://studio.example.test:8443/a","https://studio.example.test:8443/?secret=x","https://studio.example.test:8443/#a"] { XCTAssertFalse(pairing.rootDocument(URL(string:url)!)) }
    }
    func testRejectUnsafePairing() {
        for url in ["http://studio.test","https://user:pass@studio.test","https://studio.test/api","https://studio.test?foo=1","https://studio.test#foo","https://studio.test:99999"] { XCTAssertNil(Pairing(origin:url,token:token)) }
        XCTAssertNil(Pairing(origin:"https://studio.test",token:"bad"))
        XCTAssertNil(Pairing(origin:"https://studio.test",token:String(repeating:"Z",count:64)))
    }
    func testPairingRoundtrip() throws {
        let value=try XCTUnwrap(Pairing(origin:"https://studio.test",token:token))
        XCTAssertEqual(try JSONDecoder().decode(Pairing.self,from:JSONEncoder().encode(value)),value)
    }
    func testWireAllowlist() throws {
        let body=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(RequestBody(.stop,id:"123"))) as? [String:Any])
        XCTAssertEqual(body["op"] as? String,"engineering-stop"); XCTAssertEqual(body["body"] as? [String:String],["id":"123"])
    }
    func agent(_ activity:String, busy:Bool=true, state:String="ready", last:String="") throws -> Agent {
        let data=Data("""
        {"id":"a","name":"Designer","title":"UI","appearance":{"shape":"circle","color":"#123456"},"busy":\(busy),"state":"\(state)","lastStatus":"\(last)","modelSelection":{"model":"openai/gpt-test"},"engineeringJob":\(activity)}
        """.utf8)
        return try JSONDecoder().decode(Agent.self,from:data)
    }
    func testStatusActualNotDecorative() throws {
        XCTAssertEqual(try agent("null",busy:false,last:"ok").status,"Completed")
        XCTAssertFalse(try agent("null",busy:false,last:"ok").animates)
        XCTAssertEqual(try agent("null",state:"pending").status,"Needs reconciliation")
        XCTAssertTrue(try agent("null").animates)
        XCTAssertEqual(try agent("null",busy:false,last:"error").status,"Failed")
        XCTAssertFalse(try agent("{\"id\":\"j\",\"label\":\"Pause requested\",\"working\":true}").animates)
        XCTAssertEqual(try agent("{\"id\":\"j\",\"label\":\"Awaiting Mac approval\",\"working\":false}").status,"Awaiting Mac approval")
    }
    func testJobControlGates() throws {
        func job(status:String,paused:Bool=false,stop:Bool=false,queued:Bool=false,unresolved:Bool=false) throws -> Job {
            try JSONDecoder().decode(Job.self,from:Data("""
            {"id":"j","designer":"a","developer":"b","goal":"Review","stage":"audit","status":"\(status)","iteration":0,"updatedAt":1,"paused":\(paused),"stopRequested":\(stop),"reviewRequired":false,"note":"","queued":\(queued),"unresolvedRun":\(unresolved)}
            """.utf8))
        }
        XCTAssertTrue(try job(status:"ready").canStart)
        XCTAssertFalse(try job(status:"ready",paused:true).canStart)
        XCTAssertFalse(try job(status:"ready",queued:true).canStart)
        XCTAssertFalse(try job(status:"ready",unresolved:true).canStart)
        XCTAssertFalse(try job(status:"completed").canControl)
        XCTAssertTrue(try job(status:"awaiting-approval").canControl)
        XCTAssertEqual(try job(status:"running",stop:true).label,"Stop requested")
    }
    func testSnapshotDecode() throws {
        let value=try JSONDecoder().decode(Snapshot.self,from:Data("{\"backend\":\"openclaw\",\"bots\":[],\"jobs\":[],\"workerWatching\":false}".utf8))
        XCTAssertEqual(value.backend,"openclaw"); XCTAssertFalse(value.workerWatching)
    }
}
