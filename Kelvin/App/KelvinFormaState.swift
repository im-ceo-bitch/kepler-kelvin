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

// Only visual configuration is stored; no account secrets enter the renderer.
struct KelvinFormaCharacter: Codable, Equatable, Identifiable {
    var id: String = UUID().uuidString
    var name = "Kelvin"
    var shape = "cercle"
    var skin = "encre"
    var expression = "neutre"

    var normalized: Self {
        var value = self
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.name = trimmed.isEmpty ? "Kelvin" : String(trimmed.prefix(32))
        if !KelvinFormaCatalog.shapes.contains(shape) { value.shape = "cercle" }
        if !KelvinFormaCatalog.colors.contains(skin) { value.skin = "encre" }
        if !KelvinFormaCatalog.expressions.contains(expression) { value.expression = "neutre" }
        return value
    }
}

enum KelvinFormaCatalog {
    static let shapes = ["cercle", "galet", "squircle", "capsule", "triangle", "hexagone", "nuage", "goutte"]
    static let colors = ["encre", "brun", "rouge", "orange", "ambre", "vert", "turquoise", "bleu", "violet", "rose", "gris", "creme"]
    static let hex: [UInt32] = [0x0A0A0C, 0x8B5E3C, 0xE8483F, 0xF08A24, 0xF0B429, 0x3ECF8E, 0x2FBFA0, 0x3B93F0, 0x8B5CF6, 0xE152B0, 0xA3A3A3, 0xF1EFE9]
    static let expressions = ["neutre", "attentif", "surpris", "excite", "heureux", "hilare", "colere", "triste", "effraye", "mefiant", "confus", "curieux", "fier", "timide", "blase", "somnolent"]
    static let animations = ["idle", "thinking", "wink", "wide", "alert", "notify", "exclaim", "sleep", "egg", "hexagon", "play", "orbit", "burst", "comet"]
    // Combinations of existing upstream options, not new shapes or animation assets.
    static let presetColors = ["encre", "vert", "bleu", "rose", "ambre", "violet", "turquoise", "orange"]
    static let presets: [KelvinFormaCharacter] = shapes.enumerated().map { index, shape in
        KelvinFormaCharacter(id: "preset-\(shape)", shape: shape, skin: presetColors[index])
    }
}

struct KelvinFormaCollection: Codable, Equatable {
    var selected = KelvinFormaCatalog.presets[0]
    var custom: [KelvinFormaCharacter] = []

    mutating func choose(_ character: KelvinFormaCharacter) {
        selected = character.normalized
    }
    mutating func store(_ character: KelvinFormaCharacter) {
        var value = character.normalized
        if value.id.hasPrefix("preset-") { value.id = UUID().uuidString }
        if let index = custom.firstIndex(where: { $0.id == value.id }) { custom[index] = value }
        else { custom.append(value) }
        selected = value
    }
    mutating func remove(_ id: String) {
        custom.removeAll { $0.id == id }
        if selected.id == id { selected = KelvinFormaCatalog.presets[0] }
    }
    static func key(_ account: String) -> String { "kelvin.forma.collection." + account }
    static func load(account: String, defaults: UserDefaults = .standard) -> Self {
        if let data = defaults.data(forKey: key(account)), var value = try? JSONDecoder().decode(Self.self, from: data) {
            value.selected = value.selected.normalized
            value.custom = value.custom.map(\.normalized)
            return value
        }
        // Migrate the old global appearance only once, to the first active account.
        var result = Self()
        if !defaults.bool(forKey: "kelvin.forma.legacyMigrated") {
            let legacy = KelvinFormaCharacter(shape: defaults.string(forKey: "kelvin.forma.shape") ?? "cercle", skin: defaults.string(forKey: "kelvin.forma.skin") ?? "encre", expression: defaults.string(forKey: "kelvin.forma.expression") ?? "neutre")
            if legacy.shape != "cercle" || legacy.skin != "encre" || legacy.expression != "neutre" { result.store(legacy) }
            result.save(account: account, defaults: defaults)
            defaults.set(true, forKey: "kelvin.forma.legacyMigrated")
        }
        return result
    }
    func save(account: String, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key(account)) }
    }
}
