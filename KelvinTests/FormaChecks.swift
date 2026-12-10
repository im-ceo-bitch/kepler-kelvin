import Foundation
@main struct FormaChecks {
    static func main() throws {
        precondition(Set(KelvinFormaState.allCases.map(\.rawValue)) == Set(["idle","thinking","working","listening","speaking","done","alert"]))
        for tone in [KelvinTone.calm,.happy,.amused,.surprised,.caring,.serious,.thoughtful,.confident] {
            precondition(KelvinFormaState.answer(tone: tone, fresh: false) == .idle)
        }
        precondition(KelvinFormaState.answer(tone: nil, fresh: true) == .done)
        precondition(KelvinFormaState.answer(tone: .happy, fresh: true) == .done)
        precondition(KelvinFormaState.answer(tone: .thoughtful, fresh: true) == .thinking)
        precondition(KelvinFormaState.answer(tone: .caring, fresh: true) == .listening)
        let p = KelvinFormaPayload(state: .alert, size: 38, foreground: "#111111", background: "#FFFFFF", paused: true, reduced: true, interactive: false)
        let json = try JSONEncoder().encode(p)
        let keys = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        precondition(Set(keys.keys) == Set(["state","size","foreground","background","paused","reduced","interactive","shape","expression","skin","preview"]))
        let decoded = try JSONDecoder().decode(KelvinFormaPayload.self, from: json)
        precondition(decoded == p)
        precondition(p.javascript?.hasPrefix("window.kelvinFormaUpdate ? window.kelvinFormaUpdate(") == true)
        print("16 Forma state and payload checks passed")
    }
}
