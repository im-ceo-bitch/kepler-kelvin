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
        precondition(KelvinFormaCatalog.presets.count == 8)
        precondition(KelvinFormaCatalog.colors.count == 12 && KelvinFormaCatalog.hex.count == 12)
        precondition(KelvinFormaCatalog.expressions.count == 16 && KelvinFormaCatalog.animations.count == 14)
        var library = KelvinFormaCollection()
        library.choose(KelvinFormaCatalog.presets[3]); precondition(library.selected.shape == "capsule")
        library.store(KelvinFormaCharacter(name: "  Dot  ", shape: "nuage", skin: "rose", expression: "heureux"))
        precondition(library.selected.name == "Dot" && library.custom.count == 1)
        let first = library.selected.id
        var edited = library.selected; edited.skin = "bleu"; library.store(edited)
        precondition(library.custom.count == 1 && library.selected.id == first && library.selected.skin == "bleu")
        library.store(KelvinFormaCatalog.presets[2]); precondition(library.custom.count == 2 && !library.selected.id.hasPrefix("preset-"))
        library.remove(library.selected.id); precondition(library.custom.count == 1 && library.selected == KelvinFormaCatalog.presets[0])
        let suite = "forma-checks-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("goutte", forKey: "kelvin.forma.shape")
        let migrated = KelvinFormaCollection.load(account: "A", defaults: defaults)
        precondition(migrated.selected.shape == "goutte" && migrated.custom.count == 1)
        precondition(KelvinFormaCollection.load(account: "B", defaults: defaults).selected == KelvinFormaCatalog.presets[0])
        library.save(account: "A", defaults: defaults)
        precondition(KelvinFormaCollection.load(account: "A", defaults: defaults) == library)
        let invalid = KelvinFormaCharacter(name: "  ", shape: "bad", skin: "bad", expression: "bad").normalized
        precondition(invalid.name == "Kelvin" && invalid.shape == "cercle" && invalid.skin == "encre" && invalid.expression == "neutre")
        print("Forma state, payload, gallery, migration, profile isolation and persistence checks passed")
    }
}
