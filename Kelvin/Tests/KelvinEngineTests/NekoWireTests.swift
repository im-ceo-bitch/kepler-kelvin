import XCTest
@testable import KelvinEngine
final class NekoWireTests: XCTestCase {
    func frame(_ s: String) -> NekoWire.Frame { .text(Data(s.utf8)) }
    func testEndpoint() throws {
        let url = try NekoWire.endpoint(character: "Кельвин ?#"); XCTAssertEqual(url.host, "127.0.0.1"); XCTAssertNil(url.query); XCTAssertNil(url.fragment)
        XCTAssertThrowsError(try NekoWire.endpoint(port: 18789, character: "Kelvin")); XCTAssertThrowsError(try NekoWire.endpoint(character: "../api"))
    }
    func testPinnedUpstreamLanguages() throws {
        for language in NekoWire.supportedLanguages { XCTAssertNoThrow(try NekoWire.start(.audio,language:language)) }
        var session=NekoSession()
        XCTAssertThrowsError(try session.begin(.audio,microphoneConsent:true,language:"uz"))
        XCTAssertEqual(session.state,.idle)
        XCTAssertThrowsError(try NekoWire.start(.audio,language:"tr"))
    }
    func testPCM() throws {
        XCTAssertEqual(try NekoWire.microphone(Data([1,2,3,4]), rate: 16000), .binary(Data([78,69,75,79,128,62,0,0,1,2,3,4])))
        XCTAssertThrowsError(try NekoWire.microphone(Data([0]), rate: 16000)); XCTAssertThrowsError(try NekoWire.microphone(Data(count: 3842), rate: 16000)); XCTAssertThrowsError(try NekoWire.microphone(Data([0,0]), rate: 44100))
    }
    func testConsent() throws {
        var s = NekoSession(); XCTAssertThrowsError(try s.begin(.audio)); XCTAssertEqual(try s.begin(.audio, microphoneConsent: true).count, 2)
        XCTAssertThrowsError(try s.microphone(Data([0,0]), rate: 16000)); XCTAssertNil(try s.receive(frame(#"{"type":"session_started","input_mode":"text"}"#)))
        XCTAssertEqual(try s.receive(frame(#"{"type":"session_started","input_mode":"audio"}"#)), .ready(.audio))
        XCTAssertNoThrow(try s.microphone(Data([0,0]), rate: 16000)); XCTAssertThrowsError(try s.image(Data([255,216,255,217]), source: "camera", consent: false))
        _ = try s.mute(); XCTAssertThrowsError(try s.microphone(Data([0,0]), rate: 16000))
    }
    func testInterruption() throws {
        var s = NekoSession(); _ = try s.begin(.audio, microphoneConsent: true); _ = try s.receive(frame(#"{"type":"session_started","input_mode":"audio"}"#))
        _ = try s.receive(frame(#"{"type":"audio_chunk","speech_id":"old"}"#)); s.interrupt(); XCTAssertNil(try s.receive(.binary(Data([1,2]))))
        _ = try s.receive(frame(#"{"type":"audio_chunk","speech_id":"old"}"#)); XCTAssertNil(try s.receive(.binary(Data([1,2]))))
        _ = try s.receive(frame(#"{"type":"audio_chunk","speech_id":"new"}"#)); XCTAssertEqual(try s.receive(.binary(Data([1,2]))), .audio(Data([1,2]), "new"))
        XCTAssertThrowsError(try s.receive(.binary(Data([1,2]))))
    }
    func testLeaseFailure() throws {
        var s = NekoSession(); _ = try s.begin(.audio, microphoneConsent: true); _ = try s.receive(frame(#"{"type":"session_started","input_mode":"audio"}"#))
        XCTAssertEqual(try s.receive(frame(#"{"type":"status","message":"{\"code\":\"VOICE_INPUT_LEASE_REQUIRED\"}"}"#)), .status("VOICE_INPUT_LEASE_REQUIRED")); XCTAssertEqual(s.state, .failed)
        XCTAssertThrowsError(try s.microphone(Data([0,0]), rate: 16000))
    }
    func testEnd() throws {
        var s = NekoSession(); _ = try s.begin(.text); _ = try s.receive(frame(#"{"type":"session_started","input_mode":"text"}"#)); XCTAssertNoThrow(try s.text("Привет"))
        XCTAssertEqual(try s.receive(frame(#"{"type":"auto_close_mic"}"#)), .ended); XCTAssertThrowsError(try s.text("Привет"))
    }
    func testLocalConnectionRequiresConsentBeforeOpening() async throws {
        let connection = try NekoLocalConnection(character: "Kelvin")
        do { try await connection.open(.audio); XCTFail("opened without consent") }
        catch { }
        let state = await connection.state
        XCTAssertEqual(state, .idle)
    }
    func testUnknownEventsAndUnsupportedCodec() throws {
        var s = NekoSession(); _ = try s.begin(.audio, microphoneConsent: true)
        _ = try s.receive(frame(#"{"type":"session_started","input_mode":"audio"}"#))
        let unknown = frame(#"{"type":"future_event"}"#)
        XCTAssertEqual(try s.receive(unknown), .message("future_event", Data(#"{"type":"future_event"}"#.utf8)))
        _ = try s.receive(frame(#"{"type":"audio_chunk","speech_id":"ogg"}"#))
        XCTAssertEqual(try s.receive(.binary(Data("OggS".utf8))), .unsupportedAudio("ogg"))
    }
}
