import Foundation
import XCTest
@testable import KelvinEngine
final class NekoLiveTests: XCTestCase {
    private func frame(_ s:String) -> NekoWire.Frame { .text(Data(s.utf8)) }
    func testProviderInterruptionBeforeFirstChunk() throws {
        var s=NekoSession(); _=try s.begin(.audio,microphoneConsent:true)
        _=try s.receive(frame(#"{"type":"session_started","input_mode":"audio"}"#))
        XCTAssertEqual(try s.receive(frame(#"{"type":"user_activity","interrupted_speech_id":"old"}"#)),.interrupted("old"))
        _=try s.receive(frame(#"{"type":"audio_chunk","speech_id":"old"}"#)); XCTAssertNil(try s.receive(.binary(Data([0,0]))))
        _=try s.receive(frame(#"{"type":"audio_chunk","speech_id":"new"}"#)); XCTAssertEqual(try s.receive(.binary(Data([0,0]))),.audio(Data([0,0]),"new"))
    }
    func testRelayConfiguration() throws {
        let token=String(repeating:"A",count:43)
        for u in ["ws://example.com/live","wss://example.com/other","wss://u:p@example.com/live","wss://example.com/live?token=x"] { XCTAssertThrowsError(try NekoLocalConnection(relay: URL(string:u)!, bearer:token)) }
        XCTAssertThrowsError(try NekoLocalConnection(relay: URL(string:"wss://example.com/live")!, bearer:"short"))
        XCTAssertNoThrow(try NekoLocalConnection(relay: URL(string:"wss://example.com/live")!, bearer:token))
        XCTAssertThrowsError(try NekoLocalConnection(relay:URL(string:"wss://example.com/live")!,bearer:token,localCertificateSHA256:String(repeating:"a",count:64)))
        XCTAssertThrowsError(try NekoLocalConnection(relay:URL(string:"wss://127.0.0.1:49021/live")!,bearer:token,localCertificateSHA256:"short"))
    }
    func testPrivatePairing() throws {
        let now=Date(timeIntervalSince1970:1000)
        let token=String(repeating:"A",count:64), pin=String(repeating:"a",count:64)
        func code(_ endpoint:String, expiry:Double=1100, token:String=String(repeating:"A",count:64), pin:String=String(repeating:"a",count:64)) throws -> String {
            let data=try JSONSerialization.data(withJSONObject:["endpoint":endpoint,"token":token,"pin":pin,"images":true,"expires":expiry] as [String:Any])
            return "KLV1."+data.base64EncodedString()
        }
        let parsed=try NekoPairing(code:code("wss://192.168.1.4:61036/live"),now:now)
        XCTAssertEqual(parsed.endpoint.host,"192.168.1.4");XCTAssertEqual(parsed.token,token);XCTAssertEqual(parsed.pin,pin);XCTAssertTrue(parsed.images)
        for host in ["127.0.0.1","8.8.8.8","192.168.01.1","172.32.0.1","169.254.1.2","192.0.2.1","localhost","192.168.1.256","::1"] {
            XCTAssertFalse(NekoPairing.privateIPv4(host),host)
        }
        for host in ["10.0.0.1","172.16.0.1","172.31.255.1","192.168.0.1"] { XCTAssertTrue(NekoPairing.privateIPv4(host)) }
        for endpoint in ["ws://192.168.1.4:61036/live","wss://8.8.8.8:61036/live","wss://192.168.1.4:61036/other","wss://192.168.1.4:61036/live?x=y","wss://192.168.1.4/live","wss://user@192.168.1.4:61036/live"] {
            XCTAssertThrowsError(try NekoPairing(code:code(endpoint),now:now),endpoint)
        }
        XCTAssertThrowsError(try NekoPairing(code:code("wss://192.168.1.4:61036/live",expiry:999),now:now))
        XCTAssertThrowsError(try NekoPairing(code:code("wss://192.168.1.4:61036/live",expiry:5000),now:now))
        XCTAssertThrowsError(try NekoPairing(code:code("wss://192.168.1.4:61036/live",token:"bad"),now:now))
        XCTAssertThrowsError(try NekoPairing(code:code("wss://192.168.1.4:61036/live",pin:"bad"),now:now))
        #if canImport(Security) && canImport(CryptoKit)
        XCTAssertNoThrow(try NekoLocalConnection(relay:parsed.endpoint,bearer:parsed.token,localCertificateSHA256:parsed.pin))
        #endif
    }
    func testPresenceDataOnly() {
        var p=NekoPresence(); p.consume(.ready(.audio)); XCTAssertEqual(p.pose,.listening)
        p.consume(.message("gemini_response",Data(#"{"text":"Привет","turn_id":"1","isNewMessage":true}"#.utf8)))
        p.consume(.message("gemini_response",Data(#"{"text":"!","turn_id":"1"}"#.utf8))); XCTAssertEqual(p.caption,"Привет!")
        p.consume(.message("expression",Data(#"{"message":"happy"}"#.utf8))); XCTAssertEqual(p.pose,.excited)
        p.consume(.message("request_screenshot",Data(#"{"message":"capture"}"#.utf8))); XCTAssertEqual(p.pose,.excited)
        p.consume(.interrupted("old")); XCTAssertEqual(p.pose,.listening)
        p.consume(.message("response_discarded",Data("{}".utf8))); XCTAssertEqual(p.caption,"")
    }
    func testLiveTranscriptAndAcousticPresence() {
        var p=NekoPresence();p.consume(.ready(.audio))
        p.consume(.message("user_transcript",Data(#"{"text":"Проверь "}"#.utf8)))
        p.consume(.message("user_transcript",Data(#"{"text":"задачу"}"#.utf8)))
        XCTAssertEqual(p.userTranscript,"Проверь задачу")
        p.consume(.message("expression",Data(#"{"message":"happy"}"#.utf8)))
        p.consume(.audio(Data([0,64,0,64]),"a"));XCTAssertGreaterThan(p.audioLevel,0);XCTAssertEqual(p.pose,.excited)
        p.consume(.message("focus_thinking",Data(#"{"active":false}"#.utf8)));XCTAssertEqual(p.pose,.excited)
        p.playbackDrained();XCTAssertEqual(p.audioLevel,0);XCTAssertEqual(p.pose,.listening)
        p.consume(.message("user_transcript",Data(#"{"text":"новая"}"#.utf8)));XCTAssertEqual(p.userTranscript,"новая")
    }
    func testActualEmotionWireAndStaleHints() {
        var p=NekoPresence(); p.consume(.ready(.audio))
        p.consume(.message("emotion",Data(#"{"emotion":"happy","source":"neko_backend","confidence":0.82}"#.utf8)))
        XCTAssertEqual(p.pose,.excited); XCTAssertEqual(p.emotionSource,"neko_backend")
        p.consume(.message("gemini_response",Data(#"{"text":"Привет!","turn_id":"one","isNewMessage":true}"#.utf8)))
        p.consume(.message("emotion",Data(#"{"emotion":"surprised","source":"neko_text_heuristic","turn_id":"one"}"#.utf8)))
        XCTAssertEqual(p.pose,.curious); XCTAssertEqual(p.emotionSource,"neko_text_heuristic")
        p.consume(.interrupted("one"))
        p.consume(.message("emotion",Data(#"{"emotion":"happy","source":"neko_text_heuristic","turn_id":"one"}"#.utf8)))
        XCTAssertEqual(p.pose,.listening); XCTAssertNil(p.emotionSource)
        p.consume(.message("emotion",Data(#"{"emotion":"happy","source":"unknown"}"#.utf8)))
        XCTAssertEqual(p.pose,.listening)
    }
    func testImageWireLimit() throws {
        var s=NekoSession(); _=try s.begin(.audio,microphoneConsent:true); _=try s.receive(frame(#"{"type":"session_started","input_mode":"audio"}"#))
        let jpg=Data([255,216])+Data(count:1_400_000)+Data([255,217]); XCTAssertThrowsError(try s.image(jpg,source:"camera",consent:true))
    }
}
