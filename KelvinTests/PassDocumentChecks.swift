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
        print("Private document checks passed")
    }
}
