import Foundation

// The exact public state vocabulary of the upstream avatar. No chat content crosses this boundary.
enum KelvinFormaState: String, Codable, CaseIterable {
    case idle, thinking, working, listening, speaking, done, alert

    static func answer(tone: KelvinTone?, fresh: Bool) -> Self {
        guard fresh else { return .idle }
        switch tone {
        case .thoughtful, .serious: return .thinking
        case .surprised, .caring: return .listening
        case .happy, .amused, .confident, .calm, nil: return .done
        }
    }
}

struct KelvinFormaPayload: Codable, Equatable {
    let state: KelvinFormaState
    let size: Int
    let foreground: String
    let background: String
    let paused: Bool
    let reduced: Bool
    let interactive: Bool
    var shape: String = "cercle"
    var expression: String = "neutre"
    var skin: String = "encre"
    var preview: String = ""

    var javascript: String? {
        guard let data = try? JSONEncoder().encode(self), let json = String(data: data, encoding: .utf8) else { return nil }
        return "window.kelvinFormaUpdate ? window.kelvinFormaUpdate(\(json)) : false"
    }
}
