import Foundation
/// Deterministic retrieval only. No local model, embeddings, or automatic learning.
public enum ContextEngine {
    public static func select(query: String, workspace: UUID, records: [MemoryRecord], byteBudget: Int = 1800) -> [MemoryRecord] {
        func tokens(_ text: String) -> Set<String> { Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)) }
        let terms = tokens(query)
        let candidates = records.filter { $0.workspaceID == workspace && $0.confirmed && $0.shareWithModels }
        var ranked: [(MemoryRecord, Int)] = []
        for record in candidates { let score = terms.intersection(tokens(record.text)).count; if score > 0 { ranked.append((record, score)) } }
        ranked.sort { a, b in if a.1 == b.1 { return a.0.updatedAt > b.0.updatedAt }; return a.1 > b.1 }
        var remaining = byteBudget; var result: [MemoryRecord] = []
        for (record, _) in ranked where record.text.utf8.count + 16 <= remaining { result.append(record); remaining -= record.text.utf8.count + 16 }
        return result
    }
}
