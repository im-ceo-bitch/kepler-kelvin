import Foundation

/// Host-selected locale (including Kelvin's in-app language), not document-supplied strings.
struct KelvinRendererWords {
    static let keys = ["locked", "document", "lock", "reviewImport", "search", "clearSearch", "noResults", "categories", "noRecords", "authenticated", "records", "uncategorized", "favorites", "select", "deselect", "other", "accounts", "notes", "keys", "cards", "codes", "texts", "previous", "next", "hidden", "hide", "reveal", "copy", "close", "selectAll", "clearSelection", "selectionReviewNotice", "continueImport"]
    private let bundle: Bundle
    init(locale: Locale) {
        let exact = locale.identifier.replacingOccurrences(of: "_", with: "-").lowercased()
        let language = exact.split(separator: "-").first.map(String.init) ?? "en"
        let candidates = [exact, language == "pt" ? "pt-br" : language, language == "pt" ? "pt-BR" : language, "en"]
        bundle = candidates.lazy.compactMap { Bundle.module.path(forResource: $0, ofType: "lproj").flatMap(Bundle.init(path:)) }.first ?? Bundle.module
    }
    subscript(key: String) -> String { bundle.localizedString(forKey: key, value: nil, table: "Renderer") }
}
