import Foundation
import KelvinPassKit

@main struct KelvinNativeTransferChecks {
    static func main() throws {
        let source = UUID(), target = UUID()
        let base = try VaultItem(workspace: source, kind: .password, title: "Fixture", username: "demo", secret: "synthetic")
        var custom = try VaultItem(workspace: source, title: "Custom", service: "", project: "Work", fields: [.init(label: "Service", value: "sample-one"), .init(label: "Other", value: "sample-two")], classifiedKind: .apiKey)
        custom.purpose = ""; custom.metadataRevision = 4
        let items = [base, custom]
        let document = try KelvinNativeTransfer.document(title: "Fixture", items: items)
        let key = try KelvinPassSecurityEngine.generateRecoveryKey()
        let bytes = try KelvinPassSecurityEngine.seal(document, password: "fixture-password-123", recoveryKey: key)
        let opened = try KelvinPassSecurityEngine.open(bytes, password: "fixture-password-123")
        let recovered = try KelvinPassSecurityEngine.recover(bytes, recoveryKey: key)
        precondition(opened == document && recovered == document)
        for record in opened.records {
            let decoded = try KelvinNativeTransfer.decode(record, fallback: target)
            precondition(decoded == items.first { $0.id == record.id })
        }
        let empty = VaultCloudSnapshot(items: [], deleted: [])
        let plan = try KelvinNativeTransfer.plan(records: opened.records, local: empty, workspaces: [target], fallback: target)
        precondition(plan.report.added == 2 && plan.report.relocated == 2 && plan.result.items.allSatisfy { $0.workspaceID == target })
        let retry = try KelvinNativeTransfer.plan(records: opened.records, local: plan.result, workspaces: [target], fallback: target)
        precondition(retry.report.duplicates == 2 && retry.report.added == 0 && retry.result == plan.result)
        let selective = try KelvinNativeTransfer.plan(records: [opened.records[0]], local: empty, workspaces: [target], fallback: target)
        precondition(selective.report.added == 1)
        let old = try KelvinNativeTransfer.projection(custom)
        let legacyMatch = try KelvinNativeTransfer.plan(records: [old], local: .init(items: [custom], deleted: []), workspaces: [source], fallback: source)
        precondition(legacyMatch.report.duplicates == 1)
        let legacy = try KelvinNativeTransfer.plan(records: [old], local: empty, workspaces: [target], fallback: target)
        let legacyRetry = try KelvinNativeTransfer.plan(records: [old], local: legacy.result, workspaces: [target], fallback: target)
        precondition(legacy.report.added == 1 && legacyRetry.report.duplicates == 1)
        var changed = base; changed.title = "Changed locally"; changed.metadataRevision = 1
        let conflict = try KelvinNativeTransfer.plan(records: opened.records, local: .init(items: [changed], deleted: []), workspaces: [source], fallback: source)
        precondition(conflict.report.conflicts == 1 && conflict.report.added == 1 && conflict.result.items.contains(changed))
        let tomb = VaultCloudID(workspaceID: target, id: base.id)
        let deletion = try KelvinNativeTransfer.plan(records: opened.records, local: .init(items: [], deleted: [tomb]), workspaces: [target], fallback: target)
        precondition(deletion.report.deleted == 1 && deletion.report.added == 1 && deletion.result.deleted == [tomb])
        let unsupported = KelvinRecord(kind: .bankCard, title: "Unsupported", createdAtMilliseconds: 0, updatedAtMilliseconds: 0, fields: [.init(kind: .cardNumber, label: "Number", value: "fixture")])
        let skipped = try KelvinNativeTransfer.plan(records: [unsupported], local: empty, workspaces: [target], fallback: target)
        precondition(skipped.report.unsupported == 1 && skipped.result == empty)
        let emptyDoc = try KelvinNativeTransfer.document(title: "Empty", items: [])
        precondition(emptyDoc.records.isEmpty)
        let exact = try KelvinNativeTransfer.plan(records: document.records, local: empty, workspaces: [source, target], fallback: target)
        precondition(exact.report.relocated == 0 && exact.result.items == VaultCloudSnapshot(items: items, deleted: []).items)
        // Simulate Keychain write failure after the first insert; no partial state on handled failure.
        var rows: [VaultCloudID: Data] = [:]
        do {
            try KelvinNativeTransfer.insertAdditions(plan, current: empty, insert: { id, bytes in
                if !rows.isEmpty { throw KelvinError.denied }; rows[id] = bytes
            }, rollback: { id in rows.removeValue(forKey: id) })
            fatalError("Expected injected failure")
        } catch KelvinError.denied { precondition(rows.isEmpty) }
        try KelvinNativeTransfer.insertAdditions(plan, current: empty, insert: { id, bytes in rows[id] = bytes }, rollback: { id in rows.removeValue(forKey: id) })
        precondition(rows.count == 2)
        do {
            try KelvinNativeTransfer.insertAdditions(plan, current: plan.result, insert: { _, _ in fatalError("Stale preview wrote") }, rollback: { _ in fatalError("Unexpected rollback") })
            fatalError("Expected stale preview rejection")
        } catch KelvinError.denied {}
        let bad = KelvinRecord(id: opened.records[0].id, kind: opened.records[0].kind, title: opened.records[0].title, createdAtMilliseconds: opened.records[0].createdAtMilliseconds, updatedAtMilliseconds: opened.records[0].updatedAtMilliseconds, fields: Array(opened.records[0].fields.dropLast()) + [.init(kind: .customText, label: KelvinNativeTransfer.metadataLabel, value: "not-base64!")])
        let malformed = try KelvinNativeTransfer.plan(records: [bad], local: empty, workspaces: [target], fallback: target)
        precondition(malformed.report.unsupported == 1 && malformed.result == empty)
        // Same ID twice must reject the entire plan.
        do { _ = try KelvinNativeTransfer.plan(records: [old, old], local: empty, workspaces: [target], fallback: target); fatalError("Duplicate IDs accepted") } catch KelvinError.invalidInput {}
        print("Native transfer checks passed: encrypted round-trip, recovery, exact metadata, relocation, selective import, repeat, legacy projection, conflict, tombstone, unsupported, empty backup, stale preview, injected rollback, malformed metadata, duplicate IDs")
    }
}
