import Foundation
@main struct CoreChecks {
    static func main() throws {
        let w = Workspace(name: "Personal"), other = Workspace(name: "Other")
        let yes = MemoryRecord(workspaceID: w.id, category: .preferences, text: "Swift native UI", shareWithModels: true)
        let no = MemoryRecord(workspaceID: w.id, category: .preferences, text: "Swift private")
        let foreign = MemoryRecord(workspaceID: other.id, category: .projects, text: "Swift project", shareWithModels: true)
        let pending = MemoryRecord(workspaceID: w.id, category: .preferences, text: "Swift draft", confirmed: false, shareWithModels: true)
        precondition(ContextEngine.select(query: "Swift", workspace: w.id, records: [yes,no,foreign,pending]) == [yes])
        precondition(ContextEngine.select(query: "Swift", workspace: w.id, records: [yes], byteBudget: 1).isEmpty)
        precondition(ContextEngine.select(query: "Other", workspace: w.id, records: [yes]).isEmpty)
        let text = try ChatContext.prompt(input: "Swift?", history: [Message(role: .user, text: "Hello")], memory: [yes], language: "en")
        precondition(text.contains("Swift native UI") && text.contains("Hello") && text.contains("kelvin-card"))
        do { _ = try ChatContext.prompt(input: String(repeating: "a", count: 2501), history: [], memory: [], language: "en"); fatalError("oversize accepted") } catch KelvinError.invalidInput {}
        do { try TrustEngine.rejectSecrets(["prefix secret suffix"], protectedValues: ["secret"]); fatalError("secret accepted") } catch KelvinError.denied {}
        print("6 core checks passed")
    }
}
