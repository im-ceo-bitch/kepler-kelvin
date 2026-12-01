import Foundation

/// UI projection only. Provider text and expressions never grant permissions or execute actions.
public struct NekoPresence: Equatable, Sendable {
    public enum Pose: String, Sendable { case idle, listening, thinking, speaking, excited, curious, concerned, confused, success, offline }
    public private(set) var pose: Pose = .idle
    public private(set) var caption = ""
    public private(set) var turnID: String?
    public private(set) var userTranscript = ""
    public private(set) var audioLevel: Double = 0
    public private(set) var emotionSource: String?
    private var retiredEmotionTurn: String?
    private var transcriptBoundary = true
    public init() {}
    public mutating func consume(_ event: NekoWire.Event) {
        switch event {
        case .ready: pose = .listening
        case .ended, .failed, .unsupportedAudio: pose = .offline; audioLevel = 0; emotionSource = nil
        case .interrupted: retiredEmotionTurn = turnID; pose = .listening; audioLevel = 0; emotionSource = nil; transcriptBoundary = true
        case .audio(let pcm, _):
            if ![.excited,.curious,.concerned,.confused,.success].contains(pose) { pose = .speaking }
            transcriptBoundary = true
            // Bounded PCM sampling: presentation intensity, not emotional inference.
            let level = pcm.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Double in
                let count = raw.count / 2
                guard count > 0 else { return 0 }
                let strideSize = max(1,count / 256)
                var sum = 0.0, samples = 0
                for i in stride(from: 0,to:count,by:strideSize) {
                    let v = Double(Int16(bitPattern: UInt16(raw[2*i]) | (UInt16(raw[2*i+1]) << 8))) / 32768.0
                    sum += v*v; samples += 1
                }
                return min(1,sqrt(sum / Double(samples))*4)
            }
            audioLevel = audioLevel*0.35 + level*0.65
        case .status: break
        case .message(let type, let data):
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String:Any] else { return }
            switch type {
            case "session_preparing": pose = .thinking
            case "focus_thinking", "focus_state":
                if let active = obj["active"] as? Bool {
                    if active { pose = .thinking; transcriptBoundary = true }
                    else if audioLevel == 0 { pose = .listening }
                }
            case "user_transcript":
                guard let value = (obj["text"] ?? obj["transcript"]) as? String, value.utf8.count <= 65536 else { return }
                if transcriptBoundary { userTranscript = ""; transcriptBoundary = false }
                userTranscript = String((userTranscript + value).suffix(4000))
            case "gemini_response":
                guard let text = obj["text"] as? String, text.utf8.count <= 65536 else { return }
                let id = obj["turn_id"] as? String
                if obj["isNewMessage"] as? Bool == true || id != turnID { caption = ""; turnID = id; emotionSource = nil }
                caption = String((caption + text).suffix(16000))
            case "response_discarded": retiredEmotionTurn = turnID; caption = ""; turnID = nil; emotionSource = nil; pose = .thinking
            case "emotion":
                guard let value = obj["emotion"] as? String,
                      let source = obj["source"] as? String,
                      ["neko_backend", "neko_text_heuristic"].contains(source),
                      pose != .offline else { return }
                if source == "neko_text_heuristic" {
                    guard let id = obj["turn_id"] as? String, id == turnID, id != retiredEmotionTurn else { return }
                }
                switch value {
                case "happy": pose = .excited
                case "sad", "angry": pose = .concerned
                case "surprised": pose = .curious
                case "neutral": pose = audioLevel > 0 ? .speaking : .listening
                default: return
                }
                emotionSource = source
            case "expression":
                guard let value = obj["message"] as? String, value.utf8.count < 128 else { return }
                switch value.lowercased() {
                case "happy", "joy", "excited", "开心", "高兴": pose = .excited
                case "smile", "laugh", "success", "微笑": pose = .success
                case "surprised", "surprise", "curious", "惊讶": pose = .curious
                case "sad", "worried", "concerned", "悲伤", "担心": pose = .concerned
                case "confused", "疑惑": pose = .confused
                case "neutral", "idle", "normal": pose = .listening
                default: break // no dynamic invocation of upstream expression names
                }
            default: break
            }
        }
    }
    public mutating func playbackDrained() { audioLevel = 0; emotionSource = nil; if [.speaking,.excited,.curious,.concerned,.confused,.success].contains(pose) { pose = .listening } }
}
