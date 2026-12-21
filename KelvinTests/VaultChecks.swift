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
        // The old keyword router and ranker are intentionally removed. The model
        // selects numbered safe candidates; the app validates every returned index.
        let picked = try VaultSemanticSelection.decision(#"{"outcome":"match","indices":[1],"reply":"Ключи Google для Kelvin."}"#, count: 2)
        precondition(picked.indices.map { [legacy.summary, item.summary][$0].id } == [item.id])
        let noMatch = try VaultSemanticSelection.decision(#"{"outcome":"none","indices":[],"reply":"Нет точного совпадения."}"#, count: 2)
        precondition(noMatch.indices.isEmpty)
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
        // A corrected card keeps the original identity and credential bytes across devices.
        let iphone = try VaultItem(workspace: workspace, title: "Пароль от iPhone 13", service: "Apple", project: "Личное", fields: [.init(label: "Device passcode", value: "DEMO-246810")], classifiedKind: .password)
        var corrected = iphone; corrected.title = "Пароль от iPhone 13 mini"; corrected.purpose = "Код разблокировки iPhone 13 mini"; corrected.metadataRevision = 1
        let oldPhone = VaultCloudSnapshot(items: [iphone], deleted: []), newPhone = VaultCloudSnapshot(items: [corrected], deleted: [])
        let mergedPhone = try oldPhone.merged(with: newPhone); precondition(mergedPhone.items == [corrected])
        let reversePhone = try newPhone.merged(with: oldPhone); precondition(reversePhone == mergedPhone)
        precondition(corrected.summary.id == iphone.id && corrected.protectedValues == iphone.protectedValues && corrected.kind == .password)
        var invalidCorrection = corrected; invalidCorrection.fields?[0].value = "CHANGED"
        do { _ = try oldPhone.merged(with: .init(items: [invalidCorrection], deleted: [])); fatalError("changed secret accepted") } catch KelvinError.invalidInput {} catch KelvinError.denied {}
        precondition(LocalVaultIntelligence.score("найди пароль от айфона 13 минии", [corrected.title, "password"]) > 0)
        precondition(LocalVaultIntelligence.score("найди пароль от айфона 13 минии", [iphone.title, "password"]) == 0)
        let classification = try VaultAIContract.decode(VaultCardMetadata.self, answer: #"{"title":"Пароль от iPhone 13 mini","service":"Apple","project":"Личное","purpose":"Разблокировка iPhone 13 mini","kind":"password","fieldLabels":["Password"],"question":null}"#)
        try VaultAIContract.validate(classification, slotCount: 1)
        do { try VaultAIContract.validate(classification, slotCount: 2); fatalError("wrong slot count accepted") } catch KelvinError.invalidResponse {}
        let referenceMessage = Message(role: .assistant, text: "Saved", vaultCardIDs: [iphone.id])
        let genericPrompt = try ChatContext.prompt(input: "Продолжим", history: [referenceMessage], memory: [], language: "ru")
        precondition(!genericPrompt.contains(iphone.id.uuidString) && !genericPrompt.contains("vaultCardIDs"))
        // Only explicit description is serializable to the model; returned labels
        // cannot overwrite the local slot map.
        let description = "Код разблокировки iPhone 13 mini"
        let protectedPrompt = try ProtectedDescriptionInference.prompt(description, language: "ru")
        precondition(protectedPrompt.contains(description))
        precondition(!protectedPrompt.contains(secretA) && !protectedPrompt.contains(secretB))
        precondition(!protectedPrompt.contains(iphone.id.uuidString))
        let metadata = try ProtectedDescriptionInference.metadata(#"{"title":"iPhone 13 mini","service":"Apple","project":"","purpose":"Код разблокировки","kind":"password","fieldLabels":["replaced"]}"#, localLabels: ["Device passcode"])
        precondition(metadata.fieldLabels == ["Device passcode"])
        do { _ = try ProtectedDescriptionInference.metadata(#"{"title":"bad","service":"","project":"","purpose":"bad","kind":"invalid"}"#, localLabels: ["Password"]); fatalError("invalid kind accepted") } catch KelvinError.invalidResponse {}
        let since = Date(timeIntervalSince1970: 100)
        var old = Message(role: .user, text: "old", date: Date(timeIntervalSince1970: 99)); old.passContextApproved = true
        let legacyTurn = Message(role: .user, text: "reviewed before opt-in", date: Date(timeIntervalSince1970: 110))
        var allowed = Message(role: .user, text: "ordinary", date: Date(timeIntervalSince1970: 111)); allowed.passContextApproved = true
        var blocked = Message(role: .user, text: "protected description", date: Date(timeIntervalSince1970: 112), protectedAttachmentCount: 1); blocked.passContextApproved = true
        var receipt = Message(role: .assistant, text: "saved", date: Date(timeIntervalSince1970: 113), vaultCardIDs: [iphone.id]); receipt.replyToID = blocked.id; receipt.passContextApproved = true
        precondition(PassDirectContext.approvedHistory([old, legacyTurn, allowed, blocked, receipt], since: since) == [allowed])
        precondition(LocalVaultIntelligence.hasExplicitVaultScope("найди пароль от айфона"))
        precondition(!LocalVaultIntelligence.hasExplicitVaultScope("найди информацию о SwiftUI"))
        print("Local metadata contract, slot count, metadata revision and reference isolation: 9 checks passed")
        print("Vault model selection, storage and cloud merge/privacy checks passed")
    }
}
