import Foundation

@main struct VaultChecks {
    static func main() throws {
        let workspace = UUID()
        let secretA = "DEMO-client-123.apps.googleusercontent.com"
        let secretB = "GOCSPX-DEMO-123456789"
        let item = try VaultItem(workspace: workspace, title: "Google OAuth · Kelvin", service: "Google", project: "Kelvin", fields: [.init(label: "Client ID", value: secretA), .init(label: "Client Secret", value: secretB)])
        precondition(item.fields?.count == 2)
        precondition(item.protectedValues == [secretA, secretB])
        precondition(item.summary.fields.map(\.label) == ["Client ID", "Client Secret"])
        let summary = String(reflecting: item.summary)
        precondition(!summary.contains(secretA) && !summary.contains(secretB))
        let roundTrip = try JSONDecoder().decode(VaultItem.self, from: JSONEncoder().encode(item))
        precondition(roundTrip == item)
        let legacy = try VaultItem(workspace: workspace, kind: .password, title: "Old password", username: "old", secret: "legacy-secret-value")
        let oldJSON = try JSONEncoder().encode(legacy)
        var legacyDictionary = try JSONSerialization.jsonObject(with: oldJSON) as! [String: Any]
        for key in ["fields", "serviceName", "projectName"] { legacyDictionary.removeValue(forKey: key) }
        let decodedLegacy = try JSONDecoder().decode(VaultItem.self, from: JSONSerialization.data(withJSONObject: legacyDictionary))
        precondition(decodedLegacy.secret == legacy.secret && decodedLegacy.summary.fields.first?.id == legacy.id)
        precondition(VaultIntent.detect("Найди мне ключи Google-аутентификации от Kelvin") == .browse)
        precondition(VaultIntent.detect("Найди в сейфе") == .browse)
        precondition(VaultIntent.detect("Запомни пароль от iPhone 123456") == .savePassword)
        precondition(VaultIntent.detect("Запомни API ключ") == .saveAccess)
        precondition(VaultIntent.detect("Привет") == nil)
        precondition(VaultIntent.detect("Сохрани Client Secret") == .savePassword || VaultIntent.detect("Сохрани Client Secret") == .saveAccess)
        precondition(VaultSearch.rank([legacy.summary, item.summary], query: "Найди мне ключи Google-аутентификации от Kelvin").first?.id == item.id)
        precondition(VaultSearch.rank([legacy.summary, item.summary], query: "Покажи гугл авторизация келвин").first?.id == item.id)
        precondition(VaultSearch.rank([legacy.summary, item.summary], query: "Найди Cloudflare в сейфе").isEmpty)
        precondition(VaultSearch.rank([item.summary], query: secretB).isEmpty)
        do { try TrustEngine.rejectSecrets(["value: " + secretB], protectedValues: item.protectedValues); fatalError("secret accepted") } catch KelvinError.denied {}
        do { _ = try VaultItem(workspace: workspace, title: "Invalid", service: "", project: "", fields: []); fatalError("empty accepted") } catch KelvinError.invalidInput {}
        let repeated = VaultSecretField(label: "API Key", value: secretB)
        do { _ = try VaultItem(workspace: workspace, title: "Invalid", service: "", project: "", fields: [repeated, repeated]); fatalError("duplicate id accepted") } catch KelvinError.invalidInput {}
        let initial = VaultCloudSnapshot(items: [item], deleted: [])
        let second = VaultCloudSnapshot(items: [legacy], deleted: [])
        let combined = try initial.merged(with: second)
        precondition(combined.items.count == 2)
        let reverse = try second.merged(with: initial); precondition(combined == reverse)
        let repeatMerge = try combined.merged(with: combined); precondition(combined == repeatMerge)
        let removal = VaultCloudSnapshot(items: [], deleted: [item.cloudID])
        let removed = try combined.merged(with: removal)
        precondition(removed.items == [legacy] && removed.deleted == [item.cloudID])
        let stale = try removed.merged(with: initial); precondition(stale == removed)
        var changed = item; changed.lastRevealedAt = Date()
        let readOnly = try initial.merged(with: .init(items: [changed], deleted: [])); precondition(readOnly == initial)
        var conflict = item; conflict.projectName = "other"
        do { _ = try initial.merged(with: .init(items: [conflict], deleted: [])); fatalError("conflict accepted") } catch KelvinError.denied {}
        do { _ = try VaultCloudSnapshot(items: [item, item], deleted: []).validated(); fatalError("duplicate accepted") } catch KelvinError.invalidInput {}
        do { _ = try VaultCloudSnapshot(items: [item], deleted: [item.cloudID]).validated(); fatalError("live tombstone accepted") } catch KelvinError.invalidInput {}
        let decoded = try JSONDecoder().decode(VaultCloudSnapshot.self, from: JSONEncoder().encode(combined)).validated(); precondition(decoded == combined)
        do { try TrustEngine.rejectSecrets(["KVC1-" + String(repeating: "A", count: 43)], protectedValues: []); fatalError("recovery code accepted") } catch KelvinError.denied {}
        print("15 original vault checks plus 11 cloud merge/privacy checks passed")
    }
}
