import Foundation
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

/// A physical file type is independent of the user's semantic category.
struct KelvinFileIdentity: Sendable, Equatable {
    enum Kind: String, CaseIterable, Sendable {
        case photos, documents, archives, videos, audio, other
        var label: String {
            switch self { case .photos: return "Photos"; case .documents: return "Documents"; case .archives: return "Archives"; case .videos: return "Videos"; case .audio: return "Audio"; case .other: return "Other" }
        }
    }
    let kind: Kind
    let symbol: String
    let format: String
    let light: UInt32
    let dark: UInt32
    let mediaIdentifier: String?
    var isVisual: Bool { kind == .photos || kind == .videos }

    init(name: String, mediaType: String) {
        let actualExtension = (name as NSString).pathExtension.lowercased()
        let mime = mediaType.lowercased().split(separator: ";").first.map(String.init) ?? ""
        let ext = mime == "application/vnd.kelvin.pass" ? "kelvinpass" : actualExtension
        #if canImport(UniformTypeIdentifiers)
        // Some legacy/private files have no extension or MIME. Do not ask
        // UniformTypeIdentifiers to construct a dynamic type from an empty
        // or unbounded user-generated tag.
        let mimeType: UTType? = mime.isEmpty || mime.utf8.count > 255 ? nil : UTType(mimeType: mime)
        let extensionType: UTType? = ext.isEmpty || ext.utf8.count > 64 ? nil : UTType(filenameExtension: ext)
        let uti = mimeType ?? extensionType
        let type = uti?.identifier
        let image = uti?.conforms(to: .image) == true
        let movie = uti?.conforms(to: .movie) == true
        let audio = uti?.conforms(to: .audio) == true
        let archive = uti?.conforms(to: .archive) == true
        let text = uti?.conforms(to: .text) == true
        #else
        let type: String? = nil
        let image = false, movie = false, audio = false, archive = false, text = false
        #endif
        mediaIdentifier = type
        let description: (Kind, String, UInt32, UInt32)
        switch ext {
        case "kelvinpass": description = (.documents,"lock.shield",0x7948C5,0xB99AE8)
        case "pdf": description = (.documents,"doc.richtext",0xC62828,0xFF7777)
        case "json", "jsonl": description = (.documents,"curlybraces",0xA65C00,0xFFC36A)
        case "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz": description = (.archives,"doc.zipper",0x444444,0xD4D4D4)
        case "doc", "docx", "rtf", "pages": description = (.documents,"doc.text",0x205EB8,0x89B7FF)
        case "xls", "xlsx", "csv", "tsv", "numbers": description = (.documents,"tablecells",0x13753B,0x78D9A0)
        case "ppt", "pptx", "key": description = (.documents,"rectangle.on.rectangle",0xB94B10,0xFFAC79)
        case "html", "htm", "xml", "css", "js", "ts", "swift", "py", "java", "c", "cpp", "sh", "yaml", "yml": description = (.documents,"chevron.left.forwardslash.chevron.right",0xA65C00,0xFFC36A)
        case "sql", "db", "sqlite", "sqlite3": description = (.other,"cylinder",0x087D91,0x70D9E8)
        case "txt", "md", "log": description = (.documents,"doc.plaintext",0x626262,0xC6C6C6)
        default:
            if mime.hasPrefix("image/") || image || ["png","jpg","jpeg","heic","heif","webp","gif","tiff","bmp","svg","avif"].contains(ext) { description = (.photos,"photo",0x7948C5,0xB99AE8) }
            else if mime.hasPrefix("video/") || movie || ["mp4","mov","m4v","avi","mkv","webm"].contains(ext) { description = (.videos,"film",0x205EB8,0x89B7FF) }
            else if mime.hasPrefix("audio/") || audio || ["mp3","m4a","aac","wav","flac","ogg","opus"].contains(ext) { description = (.audio,"waveform",0xB32570,0xFF98D0) }
            else if mime == "application/pdf" { description = (.documents,"doc.richtext",0xC62828,0xFF7777) }
            else if mime == "application/json" { description = (.documents,"curlybraces",0xA65C00,0xFFC36A) }
            else if archive || mime == "application/zip" { description = (.archives,"doc.zipper",0x444444,0xD4D4D4) }
            else if text || mime.hasPrefix("text/") { description = (.documents,"doc.text",0x626262,0xC6C6C6) }
            else { description = (.other,"doc",0x626262,0xC6C6C6) }
        }
        (kind, symbol, light, dark) = description
        let fallback = mime == "application/pdf" ? "PDF" : mime == "application/json" ? "JSON" : mime == "application/zip" ? "ZIP" : "FILE"
        format = ext.isEmpty ? fallback : String(ext.uppercased().prefix(12))
    }
    /// Legacy category values representing physical types are not semantic tags.
    static func semanticCategory(_ value: String?) -> String? {
        guard let value, ["work","personal","travel","finance","identity","recovery"].contains(value) else { return nil }
        return value
    }
    static func matches(kind: Kind, category: String?, typeFilter: Kind?, categoryFilter: String?) -> Bool {
        (typeFilter == nil || typeFilter == kind) && (categoryFilter == nil || semanticCategory(category) == categoryFilter)
    }
}
