import Foundation
@main struct PassDocumentChecks {
    static func main() throws {
        let w = Workspace(name: "Personal")
        let zipBytes = Data([80, 75, 3, 4, 1, 2])
        let document = try VaultDocument(workspace: w.id, title: "example.zip", mediaType: "application/zip", bytes: zipBytes, cardTitle: "", caption: "Local description")
        precondition(document.cardTitle == nil && document.caption == "Local description" && document.summary.title == "example.zip")
        let encodedDocument = try JSONEncoder().encode(document)
        let decodedDocument = try JSONDecoder().decode(VaultDocument.self, from: encodedDocument)
        precondition(decodedDocument == document)
        var oldRecord = try JSONSerialization.jsonObject(with: encodedDocument) as! [String: Any]
        oldRecord.removeValue(forKey: "caption"); oldRecord.removeValue(forKey: "cardTitle")
        let legacy = try JSONDecoder().decode(VaultDocument.self, from: JSONSerialization.data(withJSONObject: oldRecord))
        precondition(legacy.caption == nil && legacy.cardTitle == nil && legacy.bytes == zipBytes)
        for badName in ["../example.zip", "/example.zip", ".", "..", "a/b.zip"] {
            do { _ = try VaultDocument(workspace: w.id, title: badName, mediaType: "application/zip", bytes: zipBytes); fatalError("unsafe filename accepted") } catch KelvinError.invalidInput {}
        }
        do { _ = try VaultDocument(workspace: w.id, title: "fake.png", mediaType: "image/png", bytes: zipBytes); fatalError("invalid PNG accepted") } catch KelvinError.invalidInput {}
        let pass = try VaultDocument(workspace: w.id, title: "Original.kelvinpass", mediaType: "application/vnd.kelvin.pass", bytes: Data([1,2,3]))
        let renamed = try pass.renamed(to: "New.kelvinpass")
        precondition(renamed.id == pass.id && renamed.workspaceID == pass.workspaceID && renamed.createdAt == pass.createdAt && renamed.bytes == pass.bytes && renamed.title == "New.kelvinpass")
        let reloaded = try JSONDecoder().decode(VaultDocument.self, from: JSONEncoder().encode(renamed))
        precondition(reloaded == renamed)
        do { _ = try pass.renamed(to: "../bad.kelvinpass"); fatalError("unsafe rename accepted") } catch KelvinError.invalidInput {}
        // Filename-only changes alter the encrypted CloudKit document reference. Existing
        // three-way merge should accept a one-sided change, reject concurrent conflicting names.
        let key = pass.id.uuidString
        let initial = KelvinFileIndex(files: [key: .init(digest: String(repeating: "A", count: 43), parts: 1)])
        let changed = KelvinFileIndex(files: [key: .init(digest: String(repeating: "B", count: 43), parts: 1)])
        let concurrent = KelvinFileIndex(files: [key: .init(digest: String(repeating: "C", count: 43), parts: 1)])
        let merged = try KelvinFileIndex.merge(local: changed, remote: initial, baseline: initial)
        precondition(merged == changed)
        do { _ = try KelvinFileIndex.merge(local: changed, remote: concurrent, baseline: initial); fatalError("conflicting rename accepted") } catch KelvinError.denied {}
        print("Private document checks passed")
    }
}
