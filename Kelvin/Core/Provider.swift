import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum Provider: String, CaseIterable, Identifiable, Codable {
    case openAI = "OpenAI", anthropic = "Claude", gemini = "Gemini"
    var id: String { rawValue }
    var example: String { switch self { case .openAI: return "gpt-4.1-mini"; case .anthropic: return "ID модели Claude из консоли"; case .gemini: return "ID модели Gemini из консоли" } }
    var host: String { switch self { case .openAI: return "api.openai.com"; case .anthropic: return "api.anthropic.com"; case .gemini: return "generativelanguage.googleapis.com" } }
    func request(model: String, key: String, messages: [Message], system: String) throws -> URLRequest {
        guard !model.isEmpty, model.count <= 150, model.range(of: "^[A-Za-z0-9._:-]+$", options: .regularExpression) != nil else { throw DomainError.invalidModel }
        guard !key.isEmpty else { throw DomainError.noKey }
        let chat = messages.map { ["role": $0.role.rawValue, "content": $0.text] }
        var url: URL; var body: [String:Any]
        switch self {
        case .openAI:
            url = URL(string: "https://api.openai.com/v1/chat/completions")!
            body = ["model":model,"stream":true,"store":false,"messages":[["role":"system","content":system]] + chat]
        case .anthropic:
            url = URL(string: "https://api.anthropic.com/v1/messages")!
            body = ["model":model,"stream":true,"max_tokens":2048,"system":system,"messages":chat]
        case .gemini:
            url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):streamGenerateContent?alt=sse")!
            body = ["systemInstruction":["parts":[["text":system]]],"contents":messages.map { ["role": $0.role == .user ? "user" : "model", "parts": [["text": $0.text]]] }]
        }
        var req = URLRequest(url: url, timeoutInterval: 90); req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type"); req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        switch self {
        case .openAI: req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        case .anthropic: req.setValue(key, forHTTPHeaderField: "x-api-key"); req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        case .gemini: req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body); return req
    }
    func event(_ data: String) throws -> (text: String, finished: Bool) {
        if data == "[DONE]" { return ("", true) }
        guard let raw = data.data(using: .utf8), let o = try JSONSerialization.jsonObject(with: raw) as? [String:Any] else { throw DomainError.invalidResponse }
        if o["error"] != nil || o["type"] as? String == "error" { throw DomainError.invalidResponse }
        switch self {
        case .openAI:
            let c = (o["choices"] as? [[String:Any]])?.first
            let finish = c?["finish_reason"] as? String
            if let finish, finish != "stop" { throw DomainError.truncated }
            return ((c?["delta"] as? [String:Any])?["content"] as? String ?? "", finish == "stop")
        case .anthropic:
            let delta = o["delta"] as? [String:Any]
            if let reason = delta?["stop_reason"] as? String, reason != "end_turn" && reason != "stop_sequence" { throw DomainError.truncated }
            return (delta?["text"] as? String ?? "", o["type"] as? String == "message_stop")
        case .gemini:
            let c = (o["candidates"] as? [[String:Any]])?.first
            let parts = (c?["content"] as? [String:Any])?["parts"] as? [[String:Any]] ?? []
            let finish = c?["finishReason"] as? String
            if let finish, finish != "STOP" { throw DomainError.truncated }
            return (parts.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined(), finish == "STOP")
        }
    }
}
