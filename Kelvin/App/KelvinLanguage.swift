import Foundation

/// Release registry, device preference and resource lookup. No SwiftUI or network dependency.
struct KelvinLanguageDescriptor: Identifiable, Equatable {
    let id: String
    let nativeName: String
    let speechLocale: String
    var isRightToLeft: Bool { id == "ar" }
}

enum KelvinLanguage {
    static let system = "system"
    static let fallback = "en"
    // Keep the old key as a compatibility field for existing Cloud snapshots/clients.
    static let legacyCloudKey = "kelvin.ui.language"
    static let preferenceKey = "kelvin.ui.language.selection.v1"
    static let catalog: [KelvinLanguageDescriptor] = [
        .init(id: "en", nativeName: "English", speechLocale: "en-US"),
        .init(id: "es", nativeName: "Español", speechLocale: "es-ES"),
        .init(id: "de", nativeName: "Deutsch", speechLocale: "de-DE"),
        .init(id: "fr", nativeName: "Français", speechLocale: "fr-FR"),
        .init(id: "ja", nativeName: "日本語", speechLocale: "ja-JP"),
        .init(id: "ko", nativeName: "한국어", speechLocale: "ko-KR"),
        .init(id: "ar", nativeName: "العربية", speechLocale: "ar-SA"),
        .init(id: "pt-BR", nativeName: "Português (Brasil)", speechLocale: "pt-BR"),
        .init(id: "ru", nativeName: "Русский", speechLocale: "ru-RU"),
        .init(id: "tr", nativeName: "Türkçe", speechLocale: "tr-TR"),
        .init(id: "it", nativeName: "Italiano", speechLocale: "it-IT"),
        .init(id: "hi", nativeName: "हिन्दी", speechLocale: "hi-IN"),
        .init(id: "id", nativeName: "Bahasa Indonesia", speechLocale: "id-ID"),
        .init(id: "uz", nativeName: "O‘zbekcha", speechLocale: "uz-UZ"),
        .init(id: "uk", nativeName: "Українська", speechLocale: "uk-UA")
    ]
    // Enable only complete tables that are registered in Xcode. Drafts stay outside the app bundle.
    static let releasedCodes: Set<String> = ["en", "ru", "es", "de", "fr", "ja", "ko", "ar", "pt-BR", "tr", "it", "hi", "id", "uz", "uk"]

    static func canonicalCode(_ raw: String) -> String? {
        let normalized = raw.replacingOccurrences(of: "_", with: "-").lowercased()
        if let exact = catalog.first(where: { $0.id.lowercased() == normalized }) { return exact.id }
        let base = normalized.split(separator: "-", omittingEmptySubsequences: false).first.map(String.init)
        guard let base, !base.isEmpty else { return nil }
        // Indonesian's legacy ISO identifier is still present in some locale data.
        let modern = base == "in" ? "id" : base
        return catalog.first { $0.id.lowercased().split(separator: "-").first.map(String.init) == modern }?.id
    }

    // The signed app bundle is immutable until process restart. Cache only
    // released tables, never user content or the selected/active locale.
    private static let mainTables: [String: Bundle] = {
        var tables: [String: Bundle] = [:]
        for code in releasedCodes { tables[code] = findTable(code, in: .main) }
        return tables
    }()
    static func resourceBundle(_ code: String, in bundle: Bundle) -> Bundle? {
        if bundle === Bundle.main { return mainTables[code] }
        return findTable(code, in: bundle)
    }
    private static func findTable(_ code: String, in bundle: Bundle) -> Bundle? {
        // Exact filesystem lookup prevents Bundle's own language fallback from making a
        // missing translation look installed. Xcode copies lproj directories here.
        guard let root = bundle.resourceURL else { return nil }
        let directory = root.appendingPathComponent(code + ".lproj", isDirectory: true)
        guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("Localizable.strings").path) else { return nil }
        return Bundle(url: directory)
    }

    static func available(in bundle: Bundle = .main) -> [KelvinLanguageDescriptor] {
        catalog.filter { releasedCodes.contains($0.id) && resourceBundle($0.id, in: bundle) != nil }
    }
    static func resolve(_ selection: String, preferred: [String], available: Set<String>) -> String {
        if selection != system, let code = canonicalCode(selection), available.contains(code) { return code }
        for preferredCode in preferred {
            if let code = canonicalCode(preferredCode), available.contains(code) { return code }
        }
        return fallback
    }
    static func prepare(defaults: UserDefaults = .standard, preferred: [String] = Locale.preferredLanguages, available: Set<String> = Set(KelvinLanguage.available().map(\.id))) {
        guard defaults.string(forKey: preferenceKey) == nil else { return }
        let legacy = defaults.string(forKey: legacyCloudKey)
        let oldSelection = legacy.flatMap(canonicalCode).flatMap { available.contains($0) ? $0 : nil }
        defaults.set(oldSelection ?? system, forKey: preferenceKey)
        // Freeze the old wire value; changing locale must not dirty a cloud snapshot.
        if legacy != "en" && legacy != "ru" {
            let initial = resolve(system, preferred: preferred, available: available)
            defaults.set(initial == "ru" ? "ru" : "en", forKey: legacyCloudKey)
        }
    }
    static func selection(defaults: UserDefaults = .standard) -> String {
        prepare(defaults: defaults)
        return defaults.string(forKey: preferenceKey) ?? system
    }
    static func cloudCode(defaults: UserDefaults = .standard) -> String {
        prepare(defaults: defaults)
        return defaults.string(forKey: legacyCloudKey) == "ru" ? "ru" : "en"
    }
    static func applyCloudCode(_ code: String, defaults: UserDefaults = .standard) {
        prepare(defaults: defaults)
        if code == "en" || code == "ru" { defaults.set(code, forKey: legacyCloudKey) }
    }
    static func resolved(_ selection: String, preferred: [String] = Locale.preferredLanguages, bundle: Bundle = .main) -> String {
        resolve(selection, preferred: preferred, available: Set(available(in: bundle).map(\.id)))
    }
    static var defaultCode: String { resolved(system) }
    static var code: String { resolved(selection()) }
    static func descriptor(_ code: String) -> KelvinLanguageDescriptor {
        catalog.first { $0.id == canonicalCode(code) } ?? catalog[0]
    }
    /// Formatting follows the interface language and the device's region; resource lookup remains on the exact released code.
    static func regionalLocale(_ code: String, device: Locale = .autoupdatingCurrent) -> Locale {
        let language = descriptor(code).id.split(separator: "-").first.map(String.init) ?? fallback
        let region = device.region?.identifier ?? Locale(identifier: descriptor(code).speechLocale).region?.identifier
        return Locale(identifier: region.map { language + "-" + $0 } ?? language)
    }
    /// Prefer a regional speech variant only when it is actually offered by the OS.
    /// Never silently substitute a different language for the user's selection.
    static func speechCandidates(_ code: String, preferred: [String] = Locale.preferredLanguages) -> [String] {
        let descriptor = descriptor(code)
        let regional = preferred.filter { canonicalCode($0) == descriptor.id && Locale(identifier: $0).region != nil }
        var seen = Set<String>()
        return (regional + [descriptor.speechLocale]).map { $0.replacingOccurrences(of: "_", with: "-") }.filter { seen.insert($0.lowercased()).inserted }
    }
    static func supportedSpeechLocale(_ code: String, supported: [String], preferred: [String] = Locale.preferredLanguages) -> String? {
        for candidate in speechCandidates(code, preferred: preferred) {
            if let match = supported.first(where: { $0.replacingOccurrences(of: "_", with: "-").caseInsensitiveCompare(candidate) == .orderedSame }) { return match }
        }
        return supported.sorted().first { canonicalCode($0) == descriptor(code).id }
    }
    static func displayDate(_ date: Date, includingTime: Bool = false, locale: Locale? = nil) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: includingTime ? .shortened : .omitted, locale: locale ?? regionalLocale(code)))
    }
    static func displayNumber(_ number: Int, locale: Locale? = nil) -> String {
        number.formatted(.number.locale(locale ?? regionalLocale(code)))
    }
    static func text(_ key: String, locale: Locale? = nil, bundle: Bundle = .main) -> String {
        let language = locale.flatMap { canonicalCode($0.identifier) } ?? code
        // A translated value identical to its key is valid. A nil value from the
        // selected table must fall back to English, then to the caller's source text.
        let missing = "\u{F0000}KelvinMissingLocalization\u{F0001}"
        for candidate in [language, fallback] {
            if let table = resourceBundle(candidate, in: bundle) {
                let value = table.localizedString(forKey: key, value: missing, table: "Localizable")
                if value != missing { return value }
            }
        }
        return key
    }
    static func format(_ key: String, _ arguments: CVarArg..., locale: Locale? = nil) -> String {
        let active = locale ?? regionalLocale(code)
        return String(format: text(key, locale: locale), locale: active, arguments: arguments)
    }
}
