import Foundation

/// Local N.E.K.O. wire codec. Transport, OS permission checks and playback are separate.
public enum NekoWire {
    public enum Failure: Error { case invalidEndpoint, invalidFrame, invalidAudio, notReady }
    public enum Mode: String, Sendable { case audio, text }
    public enum Frame: Equatable, Sendable { case text(Data), binary(Data) }
    public enum Event: Equatable, Sendable {
        case ready(Mode), ended, failed, status(String), audio(Data, String), unsupportedAudio(String), interrupted(String?), message(String, Data)
    }
    public static func endpoint(port: Int = 48911, character: String) throws -> URL {
        guard (1024...65535).contains(port), port != 18789, !character.isEmpty, character.utf8.count <= 256,
              character.rangeOfCharacter(from: .controlCharacters) == nil, !character.contains("/"), !character.contains("\\"), character != ".", character != ".." else { throw Failure.invalidEndpoint }
        var c = URLComponents(); c.scheme = "ws"; c.host = "127.0.0.1"; c.port = port; c.path = "/ws/" + character
        guard let url = c.url else { throw Failure.invalidEndpoint }; return url
    }
    static func json(_ fields: [String: Any]) throws -> Frame { .text(try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])) }
    public static func lease(_ generation: Int, engaged: Bool, muted: Bool) throws -> Frame {
        guard generation > 0 else { throw Failure.invalidFrame }
        return try json(["action":"voice_input_control", "event":"lease_sync", "engaged":engaged, "owner":engaged ? "core" : "none", "hard_muted":muted, "focus_suppressed":false, "lease_generation":generation])
    }
    public static let supportedLanguages: Set<String> = ["ru","en","zh","ja","ko","es","pt"]
    public static func start(_ mode: Mode, language: String = "ru") throws -> Frame { guard supportedLanguages.contains(language) else { throw Failure.invalidFrame }; return try json(["action":"start_session", "input_type":mode.rawValue, "new_session":false, "language":language]) }
    public static func end() throws -> Frame { try json(["action":"end_session", "reason":"user_stop"]) }
    public static func ping() throws -> Frame { try json(["action":"ping"]) }
    public static func greeting() throws -> Frame { try json(["action":"greeting_check", "is_switch":false, "reason":"reconnect"]) }
    public static func microphone(_ pcm: Data, rate: Int) throws -> Frame {
        guard [16000,48000].contains(rate), !pcm.isEmpty, pcm.count.isMultiple(of: 2), pcm.count <= rate * 24 / 100 else { throw Failure.invalidAudio }
        var data = Data("NEKO".utf8); var little = UInt32(rate).littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }; data.append(pcm); return .binary(data)
    }
    public static func playback(_ speechID: String, started: Bool) throws -> Frame {
        guard !speechID.isEmpty, speechID.utf8.count <= 256 else { throw Failure.invalidFrame }
        return try json(["action":started ? "voice_play_start" : "voice_play_end", "turnId":speechID, "source":"audio_playback"])
    }
}

/// One instance per socket; after stop/failure reconnect with a fresh instance.
public struct NekoSession: Sendable {
    public enum State: Equatable, Sendable { case idle, preparing(NekoWire.Mode), ready(NekoWire.Mode), failed, closed }
    public private(set) var state: State = .idle
    private var generation = 0
    private var muted = true
    private var headers: [String] = []
    private var discarded: Set<String> = []
    private var activeSpeech: String?
    public init() {}
    public mutating func begin(_ mode: NekoWire.Mode, microphoneConsent: Bool = false, language: String = "ru") throws -> [NekoWire.Frame] {
        guard state == .idle, mode != .audio || microphoneConsent else { throw NekoWire.Failure.notReady }
        guard NekoWire.supportedLanguages.contains(language) else { throw NekoWire.Failure.invalidFrame }
        generation += 1; muted = mode != .audio; state = .preparing(mode)
        return [try NekoWire.lease(generation, engaged: !muted, muted: muted), try NekoWire.start(mode, language: language)]
    }
    public mutating func mute() throws -> NekoWire.Frame { muted = true; generation += 1; return try NekoWire.lease(generation, engaged: false, muted: true) }
    public func microphone(_ pcm: Data, rate: Int) throws -> NekoWire.Frame {
        guard state == .ready(.audio), !muted else { throw NekoWire.Failure.notReady }; return try NekoWire.microphone(pcm, rate: rate)
    }
    public func text(_ text: String) throws -> NekoWire.Frame {
        guard case .ready = state, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.utf8.count <= 65536 else { throw NekoWire.Failure.notReady }
        return try NekoWire.json(["action":"stream_data", "input_type":"text", "data":text, "request_id":UUID().uuidString])
    }
    public func image(_ jpeg: Data, source: String, consent: Bool) throws -> NekoWire.Frame {
        guard consent, state == .ready(.audio), ["camera","screen","user_image"].contains(source), jpeg.count >= 4, jpeg.count <= 1_400_000, jpeg.starts(with: [0xff,0xd8]), jpeg.suffix(2).elementsEqual([0xff,0xd9]) else { throw NekoWire.Failure.notReady }
        return try NekoWire.json(["action":"stream_data", "input_type":source, "data":"data:image/jpeg;base64,"+jpeg.base64EncodedString(), "request_id":UUID().uuidString])
    }
    public mutating func interrupt(speechID: String? = nil) { if let speechID { discarded.insert(speechID) }; if let activeSpeech { discarded.insert(activeSpeech) }; discarded.formUnion(headers); activeSpeech = nil }
    public mutating func stop() throws -> NekoWire.Frame { interrupt(); muted = true; state = .closed; return try NekoWire.end() }
    public mutating func receive(_ frame: NekoWire.Frame) throws -> NekoWire.Event? {
        switch frame {
        case .binary(let bytes):
            guard !headers.isEmpty else { throw NekoWire.Failure.invalidFrame }; let id = headers.removeFirst()
            guard case .ready = state, !discarded.contains(id) else { return nil }
            guard !bytes.isEmpty, bytes.count <= 2_000_000 else { throw NekoWire.Failure.invalidAudio }
            if bytes.starts(with: Data("OggS".utf8)) { return .unsupportedAudio(id) }
            guard bytes.count.isMultiple(of: 2) else { throw NekoWire.Failure.invalidAudio }; activeSpeech = id; return .audio(bytes,id)
        case .text(let bytes):
            guard bytes.count <= 2_000_000, let obj = try JSONSerialization.jsonObject(with: bytes) as? [String:Any], let type = obj["type"] as? String else { throw NekoWire.Failure.invalidFrame }
            switch type {
            case "session_started":
                guard let mode = NekoWire.Mode(rawValue: obj["input_mode"] as? String ?? ""), state == .preparing(mode) else { return nil }; state = .ready(mode); return .ready(mode)
            case "session_failed": interrupt(); muted = true; state = .failed; return .failed
            case "session_ended_by_server", "auto_close_mic", "catgirl_switched": interrupt(); muted = true; state = .closed; return .ended
            case "status":
                let msg = obj["message"] as? String ?? ""; let nested = (try? JSONSerialization.jsonObject(with: Data(msg.utf8))) as? [String:Any]; let code = nested?["code"] as? String ?? "UNKNOWN"
                if code.hasPrefix("VOICE_INPUT_") { interrupt(); muted = true; state = .failed }; return .status(code)
            case "user_activity":
                guard case .ready = state else { return nil }
                let id = obj["interrupted_speech_id"] as? String
                guard id.map({ !$0.isEmpty && $0.utf8.count <= 256 }) ?? true else { throw NekoWire.Failure.invalidFrame }
                interrupt(speechID: id); return .interrupted(id)
            case "audio_chunk":
                guard let id = obj["speech_id"] as? String, !id.isEmpty, id.utf8.count <= 256, headers.count < 32, discarded.count < 1024 else { throw NekoWire.Failure.invalidFrame }
                if case .ready = state {} else { discarded.insert(id) }; headers.append(id); return nil
            default: return .message(type,bytes)
            }
        }
    }
}
