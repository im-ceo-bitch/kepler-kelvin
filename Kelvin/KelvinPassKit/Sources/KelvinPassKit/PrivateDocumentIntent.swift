import Foundation

/// A deterministic, offline intent router. No model, network, file, or secret access.
/// Its output is a proposal for an explicit user-reviewed UI action, never execution.
public enum KelvinPrivateDocumentIntent: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case account, key, note }
    public enum Scope: Equatable, Sendable {
        case choose, all, matching(kind: Kind?, query: String)
    }
    case create(Scope)
    case open(query: String)
    case exportVault
    case importFile
    case help

    fileprivate static func normalized(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().replacingOccurrences(of: "ё", with: "е").precomposedStringWithCanonicalMapping.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
    private static let exportCommands = ["make a backup", "make a backup of my vault", "create a backup of my vault", "export my entire vault", "сделай резервную копию хранилища", "сделай резервную копию всех паролей", "create a backup", "prepare a backup", "back up my vault", "backup my vault", "export vault", "export my vault", "download wallet", "сделай резервную копию", "создай резервную копию", "подготовь резервную копию", "экспортируй хранилище", "скачай кошелек", "zaxira nusxasini yarat", "créer une sauvegarde", "sicherung erstellen", "crear copia de seguridad", "criar backup", "yedek oluştur", "buat cadangan", "створи резервну копію", "バックアップを作成", "백업 만들기", "बैकअप बनाएं", "إنشاء نسخة احتياطية", "crea un backup"]
    private static let importCommands = ["import kelvin pass", "import kelvinpass", "import my passwords", "import wallet", "restore my vault", "restore wallet", "импортируй kelvin pass", "импортируй kelvinpass", "импортируй мои пароли", "импортируй пароли", "восстанови хранилище", "импортируй кошелек", "hamyonni import qilish", "importer le portefeuille", "wallet importieren", "importar cartera", "importar carteira", "cüzdanı içe aktar", "impor dompet", "імпортуй гаманець", "ウォレットをインポート", "지갑 가져오기", "वॉलेट आयात करें", "استيراد المحفظة", "importa portafoglio"]
    private static let createPrefixes = ["create a protected interactive document", "create a protected document", "create an encrypted document", "create a kelvin document", "create kelvin document", "create kelvin pass", "create a kelvin pass", "create kelvinpass", "create a file with", "create a document with", "collect", "gather", "создай защищенный интерактивный документ", "создай защищенный документ", "создай зашифрованный документ", "создай kelvin document", "создай kelvin pass", "создай kelvinpass", "создай файл со", "создай файл с", "создать файл со", "создать файл с", "создать kelvin pass", "создать защищенный документ", "собери", "собрать", "yarat kelvin pass", "kelvin pass yarat", "kelvin pass yaratish", "créer kelvin pass", "kelvin pass erstellen", "crear kelvin pass", "criar kelvin pass", "kelvin pass oluştur", "buat kelvin pass", "створи kelvin pass", "kelvin pass を作成", "kelvin pass 만들기", "kelvin pass बनाएं", "إنشاء kelvin pass", "crea kelvin pass"]
    private static let openPrefixes = ["open kelvin document", "open a kelvin document", "open kelvin pass", "open kelvinpass", "open protected document", "открой kelvin document", "открой kelvin pass", "открой kelvinpass", "открой защищенный документ", "открой документ", "открыть kelvin pass", "открыть kelvinpass", "открыть документ", "kelvin pass ni ochish", "kelvin pass ochish", "ouvrir kelvin pass", "kelvin pass öffnen", "abrir kelvin pass", "kelvin pass aç", "buka kelvin pass", "відкрий kelvin pass", "kelvin pass を開く", "kelvin pass 열기", "kelvin pass खोलें", "فتح kelvin pass", "apri kelvin pass"]
    private static let allScopes = ["all", "all records", "all my records", "all my data", "entire vault", "all vault records", "все", "все записи", "все мои записи", "все данные", "все мои данные", "все хранилище", "всеми записями", "всеми данными"]
    private static let kindWords: [(Kind, [String])] = [
        (.account, ["account", "accounts", "password", "passwords", "аккаунт", "аккаунты", "аккаунтов", "пароль", "пароли", "паролей", "паролями", "аккаунтами"]),
        (.key, ["api key", "api keys", "api ключи", "api ключей", "api ключами", "access keys", "digital keys", "ключи", "ключей", "ключами", "keys", "key"]),
        (.note, ["private notes", "secure notes", "notes", "note", "приватные заметки", "защищенные заметки", "заметки", "заметок", "заметками"])
    ]
    private static let fillers: Set<String> = ["with", "from", "for", "my", "the", "all", "a", "an", "of", "please", "с", "со", "из", "для", "мои", "моих", "моими", "все", "всеми", "всех", "пожалуйста"]
    private static func suffix(_ text: String, prefixes: [String]) -> (String, String)? {
        for prefix in prefixes.map(normalized).sorted(by: { $0.count > $1.count }) {
            if text == prefix { return (prefix, "") }
            if text.hasPrefix(prefix + " ") { return (prefix, String(text.dropFirst(prefix.count + 1))) }
        }
        return nil
    }
    private static func scope(_ remainder: String) -> Scope {
        if remainder.isEmpty { return .choose }
        if allScopes.map(normalized).contains(remainder) { return .all }
        let withoutConnectors = remainder.split(separator: " ").map(String.init).filter { !["with", "from", "for", "с", "со", "из", "для"].contains($0) }.joined(separator: " ")
        if allScopes.map(normalized).contains(withoutConnectors) { return .all }
        let words = remainder.split(separator: " ").map(String.init).filter { !fillers.contains($0) }
        let text = words.joined(separator: " ")
        if allScopes.map(normalized).contains(text) { return .all }
        guard !text.isEmpty else { return .choose }
        // If multiple kinds are mentioned, do not guess a selection.
        let padded = " " + text + " "
        let matches = kindWords.compactMap { kind, aliases -> (Kind, [String])? in
            let found = aliases.map(normalized).filter { padded.contains(" " + $0 + " ") }
            return found.isEmpty ? nil : (kind, found)
        }
        if matches.count > 1 { return .choose }
        if let (kind, aliases) = matches.first {
            var rest = padded
            for alias in aliases.sorted(by: { $0.count > $1.count }) { rest = rest.replacingOccurrences(of: " " + alias + " ", with: " ") }
            let query = rest.split(separator: " ").map { token in ["рабочими", "рабочих", "рабочие", "рабочий", "рабочего"].contains(String(token)) ? "work" : String(token) }.joined(separator: " ")
            return .matching(kind: kind, query: query)
        }
        return .matching(kind: nil, query: text)
    }
    public static func route(_ input: String) -> Self? {
        guard !input.isEmpty, input.utf8.count <= 2500 else { return nil }
        var q = normalized(input)
        // Common courtesy prefixes still use the same local-only router.
        let courtesy = ["could you", "can you", "would you", "please", "можешь", "можно", "пожалуйста"]
        for _ in 0..<2 {
            guard let (_, remainder) = suffix(q, prefixes: courtesy), !remainder.isEmpty else { break }
            q = remainder
        }
        guard !q.isEmpty else { return nil }
        let mentionsBrand = (" " + q + " ").contains(" kelvinpass ") || (" " + q + " ").contains(" kelvin pass ")
        if ["export all my passwords", "экспортируй все пароли", "сделай резервную копию всех паролей"].map(normalized).contains(q) { return .create(.matching(kind: .account, query: "")) }
        if exportCommands.map(normalized).contains(q) { return .exportVault }
        if importCommands.map(normalized).contains(q) { return .importFile }
        if suffix(q, prefixes: ["import kelvin pass", "import kelvinpass", "import my passwords", "импортируй мои пароли", "импортируй kelvinpass", "импортируй kelvin pass"]) != nil { return .importFile }
        if let (prefix, remainder) = suffix(q, prefixes: createPrefixes) {
            let proposed = scope(remainder)
            // Generic collect/gather requests are not document commands unless they name a supported record kind.
            let genericPrefixes = ["collect", "gather", "собери", "собрать", "create a file with", "create a document with", "создай файл со", "создай файл с", "создать файл со", "создать файл с"]
            if genericPrefixes.contains(prefix) {
                // Do not intercept ordinary requests to create files or gather information.
                // Multiple private types still stay local, but require manual selection.
                switch proposed {
                case .matching(let kind?, _): _ = kind
                case .all: break
                case .choose where kindWords.contains(where: { $0.1.map(normalized).contains(where: { (" " + remainder + " ").contains(" " + $0 + " ") }) }): break
                default: return mentionsBrand ? .help : nil
                }
            }
            return .create(proposed)
        }
        if let (_, remainder) = suffix(q, prefixes: openPrefixes) { return .open(query: remainder) }
        if q.hasPrefix("open ") || q.hasPrefix(normalized("открой") + " ") || q.hasPrefix(normalized("открыть") + " ") {
            let parts = q.split(separator: " ")
            if parts.last == "kelvinpass", parts.count > 2 { return .open(query: parts.dropFirst().dropLast().joined(separator: " ")) }
        }
        // Unknown Kelvin Pass requests stay in a local action chooser, not in provider review.
        if mentionsBrand { return .help }
        return nil
    }
}

/// A local selection candidate contains only metadata, not field values or account usernames.
public struct KelvinPrivateDocumentCandidate: Equatable, Sendable {
    public let id: UUID
    public let kind: KelvinPrivateDocumentIntent.Kind
    public let metadata: [String]
    public init(id: UUID, kind: KelvinPrivateDocumentIntent.Kind, metadata: [String]) {
        self.id = id; self.kind = kind; self.metadata = metadata
    }
}

public enum KelvinPrivateDocumentSelection {
    // Conservative whole-token matching. Never broaden an unmatched query into all records.
    private static func words(_ text: String) -> Set<String> {
        let aliases: [String: String] = ["рабочие": "work", "рабочий": "work", "рабочих": "work", "рабочими": "work", "работа": "work", "работы": "work", "personal": "personal", "личный": "personal", "личные": "personal", "личное": "personal"]
        return Set(KelvinPrivateDocumentIntent.normalized(text).split(separator: " ").map { aliases[String($0)] ?? String($0) })
    }
    public static func matches(query: String, metadata: [String]) -> Bool {
        guard query.utf8.count <= 2500 else { return false }
        let requested = words(query)
        guard !requested.isEmpty else { return query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return requested.isSubset(of: words(metadata.joined(separator: " ")))
    }
    public static func proposedIDs(scope: KelvinPrivateDocumentIntent.Scope, candidates: [KelvinPrivateDocumentCandidate]) -> Set<UUID> {
        switch scope {
        case .choose: return []
        case .all: return Set(candidates.map(\.id))
        case .matching(let kind, let query):
            guard query.utf8.count <= 2500 else { return [] }
            let requested = words(query)
            guard kind != nil || !requested.isEmpty else { return [] }
            guard !requested.isEmpty || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
            return Set(candidates.filter { candidate in
                (kind == nil || candidate.kind == kind) && (requested.isEmpty || requested.isSubset(of: words(candidate.metadata.joined(separator: " "))))
            }.map(\.id))
        }
    }
}
