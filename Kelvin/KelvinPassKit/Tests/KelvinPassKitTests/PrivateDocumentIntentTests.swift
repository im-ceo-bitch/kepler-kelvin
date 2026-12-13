import XCTest
@testable import KelvinPassKit

final class PrivateDocumentIntentTests: XCTestCase {
    func testCreateAndExplicitScope() {
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Create a protected document"), .create(.choose))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Создай файл со всеми рабочими аккаунтами"), .create(.matching(kind: .account, query: "work")))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Create a file with all my work accounts"), .create(.matching(kind: .account, query: "work")))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Собери мои API-ключи"), .create(.matching(kind: .key, query: "")))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Create Kelvin Pass with all records"), .create(.all))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Create Kelvin Pass with keys and passwords"), .create(.choose))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Create Kelvin Pass for Acme"), .create(.matching(kind: nil, query: "acme")))
    }
    func testTransferAndOpen() {
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Сделай резервную копию!"), .exportVault)
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Import my passwords"), .importFile)
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Open Kelvin Document Business"), .open(query: "business"))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Открой Personal.kelvinpass"), .open(query: "personal"))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Open Kelvin Pass"), .open(query: ""))
    }
    func testLocalLanguageShortcuts() {
        for value in ["Crear Kelvin Pass", "Kelvin Pass oluştur", "Créer Kelvin Pass", "Kelvin Pass を作成", "إنشاء Kelvin Pass"] { XCTAssertEqual(KelvinPrivateDocumentIntent.route(value), .create(.choose), value) }
        for value in ["Zaxira nusxasini yarat", "Criar backup", "Yedek oluştur", "バックアップを作成", "إنشاء نسخة احتياطية"] { XCTAssertEqual(KelvinPrivateDocumentIntent.route(value), .exportVault, value) }
    }
    func testUnrecognizedAndBoundedInput() {
        for value in ["What is the weather?", "Collect stamps", "Gather information", "Find my GitHub password", "Save note hello", "Create a file with code", "Создай файл с текстом стихотворения", "", String(repeating: "x", count: 2501)] { XCTAssertNil(KelvinPrivateDocumentIntent.route(value), value.prefix(30).description) }
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("What is a .kelvinpass file?"), .help)
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Create Kelvin Pass with my"), .create(.choose))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Create a file with all my records"), .create(.all))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Create a file with .kelvinpass"), .help)
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Please create a file with all my work accounts"), .create(.matching(kind: .account, query: "work")))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Можешь создать файл с моими паролями"), .create(.matching(kind: .account, query: "")))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Export all my passwords"), .create(.matching(kind: .account, query: "")))
        XCTAssertEqual(KelvinPrivateDocumentIntent.route("Собери мои ключи и пароли"), .create(.choose))
    }
    func testAllReleasedLanguageShortcutFamilies() {
        // Basic command phrases, not unconstrained multilingual NLP.
        let phrases: [(String, String, String, String)] = [
            ("Create Kelvin Pass", "Open Kelvin Pass", "Make a backup", "Import wallet"),
            ("Создай Kelvin Pass", "Открой Kelvin Pass", "Сделай резервную копию", "Импортируй кошелек"),
            ("Kelvin Pass yarat", "Kelvin Pass ochish", "Zaxira nusxasini yarat", "Hamyonni import qilish"),
            ("Створи Kelvin Pass", "Відкрий Kelvin Pass", "Створи резервну копію", "Імпортуй гаманець"),
            ("إنشاء Kelvin Pass", "فتح Kelvin Pass", "إنشاء نسخة احتياطية", "استيراد المحفظة"),
            ("Kelvin Pass erstellen", "Kelvin Pass öffnen", "Sicherung erstellen", "Wallet importieren"),
            ("Crear Kelvin Pass", "Abrir Kelvin Pass", "Crear copia de seguridad", "Importar cartera"),
            ("Créer Kelvin Pass", "Ouvrir Kelvin Pass", "Créer une sauvegarde", "Importer le portefeuille"),
            ("Kelvin Pass बनाएं", "Kelvin Pass खोलें", "बैकअप बनाएं", "वॉलेट आयात करें"),
            ("Buat Kelvin Pass", "Buka Kelvin Pass", "Buat cadangan", "Impor dompet"),
            ("Crea Kelvin Pass", "Apri Kelvin Pass", "Crea un backup", "Importa portafoglio"),
            ("Kelvin Pass を作成", "Kelvin Pass を開く", "バックアップを作成", "ウォレットをインポート"),
            ("Kelvin Pass 만들기", "Kelvin Pass 열기", "백업 만들기", "지갑 가져오기"),
            ("Criar Kelvin Pass", "Abrir Kelvin Pass", "Criar backup", "Importar carteira"),
            ("Kelvin Pass oluştur", "Kelvin Pass aç", "Yedek oluştur", "Cüzdanı içe aktar")
        ]
        for (create, open, backup, restore) in phrases {
            XCTAssertEqual(KelvinPrivateDocumentIntent.route(create), .create(.choose), create)
            XCTAssertEqual(KelvinPrivateDocumentIntent.route(open), .open(query: ""), open)
            XCTAssertEqual(KelvinPrivateDocumentIntent.route(backup), .exportVault, backup)
            XCTAssertEqual(KelvinPrivateDocumentIntent.route(restore), .importFile, restore)
        }
    }
    func testMetadataOnlySelectionNeverBroadensEmptyOrUnmatchedRequests() {
        let account = KelvinPrivateDocumentCandidate(id: UUID(), kind: .account, metadata: ["GitHub", "Рабочий проект"])
        let personal = KelvinPrivateDocumentCandidate(id: UUID(), kind: .account, metadata: ["GitHub", "Personal"])
        let key = KelvinPrivateDocumentCandidate(id: UUID(), kind: .key, metadata: ["GitHub", "Work"])
        let candidates = [account, personal, key]
        XCTAssertEqual(KelvinPrivateDocumentSelection.proposedIDs(scope: .matching(kind: .account, query: "work"), candidates: candidates), [account.id])
        XCTAssertEqual(KelvinPrivateDocumentSelection.proposedIDs(scope: .matching(kind: .key, query: "github"), candidates: candidates), [key.id])
        XCTAssertEqual(KelvinPrivateDocumentSelection.proposedIDs(scope: .matching(kind: nil, query: "github work"), candidates: candidates), [account.id, key.id])
        XCTAssertEqual(KelvinPrivateDocumentSelection.proposedIDs(scope: .matching(kind: nil, query: "unknown"), candidates: candidates), [])
        XCTAssertEqual(KelvinPrivateDocumentSelection.proposedIDs(scope: .matching(kind: nil, query: ""), candidates: candidates), [])
        XCTAssertEqual(KelvinPrivateDocumentSelection.proposedIDs(scope: .choose, candidates: candidates), [])
        XCTAssertEqual(KelvinPrivateDocumentSelection.proposedIDs(scope: .all, candidates: candidates), [account.id, personal.id, key.id])
        XCTAssertFalse(KelvinPrivateDocumentSelection.matches(query: "git", metadata: ["GitHub"]))
    }
}
