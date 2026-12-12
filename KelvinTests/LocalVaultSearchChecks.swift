import Foundation

@main struct LocalVaultSearchChecks {
    static func main() throws {
        let w = UUID()
        func card(_ title: String, service: String = "", label: String = "Password", value: String = "secret-value-987") throws -> VaultItemSummary {
            try VaultItem(workspace: w, title: title, service: service, project: "", fields: [.init(label: label, value: value)]).summary
        }
        let exact = try card("MacBook")
        let typo = try card("Macbok")
        let unrelated = try card("iPhone")
        let byService = try card("Account", service: "MacBook")
        let byLabel = try card("Account", label: "MacBook")
        precondition(LocalVaultSearch.cards([], query: "MacBook").isEmpty)
        precondition(LocalVaultSearch.cards([unrelated], query: "MacBook").isEmpty)
        precondition(LocalVaultSearch.cards([typo, exact], query: "MacBook").map { $0.id } == [exact.id, typo.id])
        precondition(LocalVaultSearch.cards([byService], query: "MacBook") == [byService])
        precondition(LocalVaultSearch.cards([byLabel], query: "MacBook") == [byLabel])
        precondition(LocalVaultSearch.cards([exact], query: "secret-value-987").isEmpty)
        let cards = try (0..<15).map { _ in try card("MacBook") }
        let expectedCards = cards.sorted { $0.id.uuidString < $1.id.uuidString }.prefix(10).map { $0.id }
        precondition(LocalVaultSearch.cards(Array(cards.reversed()), query: "MacBook").map { $0.id } == expectedCards)
        func doc(_ title: String, caption: String? = nil, category: VaultDocumentCategory? = nil) throws -> VaultDocumentSummary {
            var summary = try VaultDocument(workspace: w, title: title, mediaType: "text/plain", bytes: Data("secret-value-987".utf8), caption: caption).summary
            summary.category = category
            return summary
        }
        let passport = try doc("Passport.txt")
        let finance = try doc("Records.txt", category: .finance)
        let caption = try doc("Notes.txt", caption: "Passport")
        precondition(LocalVaultSearch.documents([], query: "passport").isEmpty)
        precondition(LocalVaultSearch.documents([finance], query: "passport").isEmpty)
        precondition(LocalVaultSearch.documents([passport], query: "passport") == [passport])
        precondition(LocalVaultSearch.documents([finance], query: "finance") == [finance])
        precondition(LocalVaultSearch.documents([caption], query: "passport") == [caption])
        precondition(LocalVaultSearch.documents([passport], query: "secret-value-987").isEmpty)
        let docs = try (0..<15).map { _ in try doc("Passport.txt") }
        let expectedDocs = docs.sorted { $0.id.uuidString < $1.id.uuidString }.prefix(10).map { $0.id }
        precondition(LocalVaultSearch.documents(Array(docs.reversed()), query: "passport").map { $0.id } == expectedDocs)
        print("14 LocalVaultSearch checks passed")
    }
}
