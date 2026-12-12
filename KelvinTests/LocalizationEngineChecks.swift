import Foundation

@main struct LocalizationEngineChecks {
    static func main() throws {
        let available: Set<String> = ["en", "ru"]
        let all = Set(KelvinLanguage.catalog.map(\.id))
        precondition(all.count == 15 && KelvinLanguage.catalog.count == 15)
        precondition(KelvinLanguage.canonicalCode("pt_BR") == "pt-BR")
        precondition(KelvinLanguage.canonicalCode("uz-Latn-UZ") == "uz")
        precondition(KelvinLanguage.canonicalCode("in-ID") == "id")
        precondition(KelvinLanguage.canonicalCode("zh-Hans") == nil)
        precondition(KelvinLanguage.resolve("system", preferred: ["de-DE", "ru-RU", "en-GB"], available: available) == "ru")
        precondition(KelvinLanguage.resolve("system", preferred: ["de-DE"], available: available) == "en")
        precondition(KelvinLanguage.resolve("en", preferred: ["ru-RU"], available: available) == "en")
        precondition(KelvinLanguage.resolve("ja", preferred: ["ru-RU"], available: available) == "ru")
        for descriptor in KelvinLanguage.catalog {
            precondition(KelvinLanguage.resolve("system", preferred: [descriptor.speechLocale], available: all) == descriptor.id)
        }
        precondition(KelvinLanguage.descriptor("ar-SA").isRightToLeft)
        precondition(!KelvinLanguage.descriptor("ru-RU").isRightToLeft)

        // Native Experience: presentation language is distinct from device region.
        let germanUS = KelvinLanguage.regionalLocale("de", device: Locale(identifier: "en-US"))
        precondition(germanUS.language.languageCode?.identifier == "de")
        precondition(germanUS.region?.identifier == "US")
        let portuguese = KelvinLanguage.regionalLocale("pt-BR", device: Locale(identifier: "pt-PT"))
        precondition(portuguese.language.languageCode?.identifier == "pt")
        precondition(portuguese.region?.identifier == "PT")
        let number = 12345
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        for descriptor in KelvinLanguage.catalog {
            let region = Locale(identifier: descriptor.speechLocale)
            let display = KelvinLanguage.regionalLocale(descriptor.id, device: region)
            precondition(KelvinLanguage.canonicalCode(display.identifier) == descriptor.id)
            precondition(!KelvinLanguage.displayNumber(number, locale: display).isEmpty)
            let short = KelvinLanguage.displayDate(date, locale: display)
            let long = KelvinLanguage.displayDate(date, includingTime: true, locale: display)
            precondition(!short.isEmpty && !long.isEmpty && short != long)
            precondition(KelvinLanguage.supportedSpeechLocale(descriptor.id, supported: [descriptor.speechLocale], preferred: []) == descriptor.speechLocale)
        }
        precondition(KelvinLanguage.displayNumber(number, locale: Locale(identifier: "de-DE")) == "12.345")
        precondition(KelvinLanguage.displayNumber(number, locale: Locale(identifier: "en-US")) == "12,345")
        precondition(KelvinLanguage.speechCandidates("en", preferred: ["ru-RU", "en_GB", "en-US", "en-GB"]) == ["en-GB", "en-US"])
        precondition(KelvinLanguage.supportedSpeechLocale("en", supported: ["en-US", "en-GB"], preferred: ["en-GB"]) == "en-GB")
        precondition(KelvinLanguage.supportedSpeechLocale("en", supported: ["en_AU"], preferred: []) == "en_AU")
        precondition(KelvinLanguage.supportedSpeechLocale("uz", supported: ["en-US", "ru-RU"], preferred: ["en-US"]) == nil)
        precondition(KelvinLanguage.supportedSpeechLocale("ar", supported: ["ar-EG", "en-US"], preferred: ["ar-EG"]) == "ar-EG")


        let name = "KelvinLocalizationChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("ru", forKey: KelvinLanguage.legacyCloudKey)
        KelvinLanguage.prepare(defaults: defaults, preferred: ["en"], available: available)
        precondition(KelvinLanguage.selection(defaults: defaults) == "ru")
        defaults.set("system", forKey: KelvinLanguage.preferenceKey)
        KelvinLanguage.applyCloudCode("en", defaults: defaults)
        precondition(KelvinLanguage.selection(defaults: defaults) == "system")
        precondition(KelvinLanguage.cloudCode(defaults: defaults) == "en")
        defaults.set("ru", forKey: KelvinLanguage.preferenceKey)
        precondition(KelvinLanguage.cloudCode(defaults: defaults) == "en")
        KelvinLanguage.applyCloudCode("ja", defaults: defaults)
        precondition(KelvinLanguage.cloudCode(defaults: defaults) == "en")
        defaults.removePersistentDomain(forName: name)
        KelvinLanguage.prepare(defaults: defaults, preferred: ["ru-RU"], available: available)
        precondition(KelvinLanguage.selection(defaults: defaults) == "system")
        precondition(KelvinLanguage.cloudCode(defaults: defaults) == "ru")

        // Real resource lookup, including an intentionally incomplete test translation.
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: fixture) }
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "ac.kelvin.localization.fixture", "CFBundleDevelopmentRegion": "en", "CFBundlePackageType": "BNDL"]
        let info = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try info.write(to: fixture.appendingPathComponent("Info.plist"))
        let bundle = Bundle(url: fixture)!
        let resourceRoot = bundle.resourceURL ?? fixture
        for (code, contents) in [("en", "\"same\" = \"English value\";\n\"fallback\" = \"English fallback\";"), ("ru", "\"same\" = \"same\";"), ("ja", "\"same\" = \"日本語\";")] {
            let dir = resourceRoot.appendingPathComponent(code + ".lproj", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try contents.write(to: dir.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
        }
        precondition(Set(KelvinLanguage.available(in: bundle).map(\.id)) == available.union(["ja"]))
        precondition(KelvinLanguage.text("same", locale: Locale(identifier: "ru"), bundle: bundle) == "same")
        precondition(KelvinLanguage.text("fallback", locale: Locale(identifier: "ru"), bundle: bundle) == "English fallback")
        precondition(KelvinLanguage.text("fallback", locale: Locale(identifier: "de"), bundle: bundle) == "English fallback")
        precondition(KelvinLanguage.text("unknown", locale: Locale(identifier: "ru"), bundle: bundle) == "unknown")
        // Exercise real resource tables as Foundation bundles, not just synthetic examples.
        if CommandLine.arguments.count > 1 {
            let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            let realFixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bundle", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: realFixture) }
            try FileManager.default.createDirectory(at: realFixture, withIntermediateDirectories: true)
            var realPlist = plist
            realPlist["CFBundleIdentifier"] = "ac.kelvin.localization.real." + UUID().uuidString
            try PropertyListSerialization.data(fromPropertyList: realPlist, format: .xml, options: 0).write(to: realFixture.appendingPathComponent("Info.plist"))
            let realBundle = Bundle(url: realFixture)!
            let realRoot = realBundle.resourceURL ?? realFixture
            for code in KelvinLanguage.releasedCodes {
                let input = source.appendingPathComponent(code + ".lproj", isDirectory: true)
                let target = realRoot.appendingPathComponent(code + ".lproj", isDirectory: true)
                if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
                try FileManager.default.copyItem(at: input, to: target)
            }
            precondition(Set(KelvinLanguage.available(in: realBundle).map(\.id)) == KelvinLanguage.releasedCodes)
            let examples = ["en": "Language", "ru": "Язык", "es": "Idioma", "de": "Sprache", "fr": "Langue", "ja": "言語", "ko": "언어", "ar": "اللغة", "pt-BR": "Idioma", "tr": "Dil", "it": "Lingua", "hi": "भाषा", "id": "Bahasa", "uz": "Til", "uk": "Мова"]
            precondition(Set(examples.keys) == KelvinLanguage.releasedCodes)
            for (code, expected) in examples {
                let locale = Locale(identifier: code)
                precondition(KelvinLanguage.text("Language", locale: locale, bundle: realBundle) == expected)
                let pattern = KelvinLanguage.text("Matching records: %lld.", locale: locale, bundle: realBundle)
                let formattedNumber = String(format: "%lld", locale: locale, arguments: [Int64(42)])
                precondition(String(format: pattern, locale: locale, arguments: [Int64(42)]).contains(formattedNumber))
                let receipt = KelvinLanguage.text("Saved in Vault: %@.", locale: locale, bundle: realBundle)
                precondition(String(format: receipt, locale: locale, arguments: ["TEST_CARD"]).contains("TEST_CARD"))
            }
            precondition(KelvinLanguage.resolve("system", preferred: ["fr-CA"], available: KelvinLanguage.releasedCodes) == "fr")
            precondition(KelvinLanguage.resolve("system", preferred: ["ja-JP", "es-MX"], available: KelvinLanguage.releasedCodes) == "ja")
            precondition(KelvinLanguage.resolve("system", preferred: ["pt-PT"], available: KelvinLanguage.releasedCodes) == "pt-BR")
            for descriptor in KelvinLanguage.catalog {
                precondition(KelvinLanguage.resolve("system", preferred: [descriptor.speechLocale], available: KelvinLanguage.releasedCodes) == descriptor.id)
            }
        }
        print("Localization engine checks passed (15 language mappings, preferences, Cloud compatibility, resource gating and fallback)")
    }
}
