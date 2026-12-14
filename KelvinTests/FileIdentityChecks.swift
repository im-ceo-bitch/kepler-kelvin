import Foundation

@main struct FileIdentityChecks {
    static func main() {
        typealias I = KelvinFileIdentity
        let fixtures: [(String, String, I.Kind, String)] = [
            ("Photo-1.PNG", "application/octet-stream", .photos, "PNG"),
            ("photo.heic", "image/heic", .photos, "HEIC"),
            ("animation.gif", "image/gif", .photos, "GIF"),
            ("console-update.zip", "application/zip", .archives, "ZIP"),
            ("archive.tar.gz", "application/gzip", .archives, "GZ"),
            ("Config.json", "application/json", .documents, "JSON"),
            ("Contract.pdf", "application/pdf", .documents, "PDF"),
            ("Budget.xlsx", "application/octet-stream", .documents, "XLSX"),
            ("Slides.pptx", "application/octet-stream", .documents, "PPTX"),
            ("project.swift", "text/plain", .documents, "SWIFT"),
            ("clip.mov", "video/quicktime", .videos, "MOV"),
            ("song.m4a", "audio/mp4", .audio, "M4A"),
            ("db.sqlite", "application/octet-stream", .other, "SQLITE"),
            ("Account.kelvinpass", "application/octet-stream", .documents, "KELVINPASS"),
            ("Account.png", "application/vnd.kelvin.pass", .documents, "KELVINPASS"),
            ("file", "application/pdf", .documents, "PDF"),
            ("file", "application/json", .documents, "JSON"),
            ("unknown.zzzz", "application/octet-stream", .other, "ZZZZ")]
        for (name, mime, kind, format) in fixtures {
            let actual = I(name: name, mediaType: mime)
            precondition(actual.kind == kind && actual.format == format, "classification: \(name)")
        }
        precondition(I(name: "file.pdf", mediaType: "").symbol != I(name: "file.zip", mediaType: "").symbol)
        precondition(I(name: "file.json", mediaType: "").symbol == "curlybraces")
        precondition(I.matches(kind: .photos, category: "work", typeFilter: .photos, categoryFilter: "work"))
        precondition(!I.matches(kind: .photos, category: "work", typeFilter: .documents, categoryFilter: "work"))
        precondition(!I.matches(kind: .photos, category: "work", typeFilter: .photos, categoryFilter: "personal"))
        precondition(I.matches(kind: .photos, category: "photos", typeFilter: .photos, categoryFilter: nil))
        precondition(I.semanticCategory("photos") == nil && I.semanticCategory("archives") == nil)
        precondition(I.matches(kind: .archives, category: "finance", typeFilter: nil, categoryFilter: "finance"))
        precondition(I.matches(kind: .other, category: nil, typeFilter: nil, categoryFilter: nil))
        print("18 type fixtures and 9 identity/filter assertions passed")
    }
}
