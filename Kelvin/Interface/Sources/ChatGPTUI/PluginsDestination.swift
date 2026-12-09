import Foundation

public enum PluginPermission: String, CaseIterable, Sendable {
    case ask = "Always ask", read = "Allow read actions", lowRisk = "Allow low-risk actions", all = "Allow all actions"
    public var shortLabel: String { self == .lowRisk ? "Allow low-risk" : rawValue }
    public var detail: String {
        switch self {
        case .ask: "ChatGPT will ask before reading or making changes."
        case .read: "ChatGPT can read without asking, but will ask before making changes."
        case .lowRisk:
            "ChatGPT will automatically approve low-risk actions but may deny actions involving sensitive information. Learn more"
        case .all: "ChatGPT won’t ask before reading or taking action. This comes with elevated risk. Learn more"
        }
    }
}
/// Presentation choices only. This state grants no actual service access or permissions.
public struct PluginCatalogPresentationState: Equatable, Sendable {
    public private(set) var installedIDs: Set<String>
    public private(set) var permissionOverrides: [String: PluginPermission] = [:]
    public private(set) var accounts: [String: [String]] = [:]
    public var search = ""
    public init(installedIDs: Set<String> = Set(PluginFixture.installed.map(\.id))) { self.installedIDs = installedIDs }
    public func permission(for id: String) -> PluginPermission { permissionOverrides[id] ?? .lowRisk }
    public mutating func setPermission(_ permission: PluginPermission, for id: String) {
        if permission == .lowRisk {
            permissionOverrides.removeValue(forKey: id)
        } else {
            permissionOverrides[id] = permission
        }
    }
    public mutating func resetPermission(for id: String) { permissionOverrides.removeValue(forKey: id) }
    public mutating func install(_ id: String) { installedIDs.insert(id) }
    public mutating func uninstall(_ id: String) {
        installedIDs.remove(id)
        permissionOverrides.removeValue(forKey: id)
        accounts.removeValue(forKey: id)
    }
    public func connectedAccounts(for id: String) -> [String] {
        accounts[id] ?? (installedIDs.contains(id) ? ["alex@example.com"] : [])
    }
    @discardableResult public mutating func addSampleAccount(_ email: String, for id: String) -> Bool {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard email.contains("@"), !email.contains(" ") else { return false }
        var values = connectedAccounts(for: id)
        guard !values.contains(where: { $0.caseInsensitiveCompare(email) == .orderedSame }) else { return false }
        values.append(email)
        accounts[id] = values
        installedIDs.insert(id)
        return true
    }
    public mutating func removeAccount(_ email: String, for id: String) {
        accounts[id] = connectedAccounts(for: id).filter { $0 != email }
    }
}

public struct PluginFixture: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let subtitle: String
    public let symbol: String
    public let tintName: String
    public init(id: String, name: String, subtitle: String, symbol: String, tintName: String) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.symbol = symbol
        self.tintName = tintName
    }
    public static var all: [PluginFixture] { installed + popular.filter { !installed.contains($0) } + noteworthy }
    public static let installed =
        [
            PluginFixture(
                id: "figma", name: "Figma", subtitle: "Design and collaborate", symbol: "square.stack.3d.up.fill",
                tintName: "purple"),
            PluginFixture(
                id: "youtube", name: "YouTube", subtitle: "Find and explore videos", symbol: "play.rectangle",
                tintName: "red"),
            PluginFixture(
                id: "docs", name: "Google Docs", subtitle: "Create and edit documents", symbol: "doc.text.fill",
                tintName: "blue"),
            PluginFixture(
                id: "cash", name: "Cash App", subtitle: "Review sample finances", symbol: "dollarsign.circle.fill",
                tintName: "green"),
            PluginFixture(
                id: "github", name: "GitHub", subtitle: "Explore projects and code",
                symbol: "chevron.left.forwardslash.chevron.right", tintName: "white"),
            PluginFixture(
                id: "gmail", name: "Gmail", subtitle: "Read and manage Gmail", symbol: "envelope.fill", tintName: "red"),
            PluginFixture(
                id: "drive", name: "Google Drive", subtitle: "Drive, Docs, Sheets or Slides",
                symbol: "externaldrive.fill", tintName: "green")
        ]
        + [
            "Notion", "Slack", "Calendar", "Linear", "Dropbox", "OneDrive", "Maps", "Weather", "Tasks", "Notes",
            "Photos", "Contacts"
        ].map {
            PluginFixture(
                id: $0.lowercased(), name: $0, subtitle: "Explore your sample workspace",
                symbol: "square.grid.2x2.fill", tintName: "blue")
        }
    static let popular = [
        installed[5],
        PluginFixture(
            id: "desktop", name: "Remote Desktop Commander", subtitle: "Build and automate, anywhere",
            symbol: "desktopcomputer", tintName: "white"), installed[6],
        PluginFixture(
            id: "flaim", name: "Flaim Fantasy", subtitle: "Fantasy Sports Analysis", symbol: "flame", tintName: "white")
    ]
    static let noteworthy = [
        PluginFixture(
            id: "adobe", name: "Adobe", subtitle: "Design, combine, and edit", symbol: "a.square.fill", tintName: "red"),
        PluginFixture(
            id: "ideas", name: "Ideas", subtitle: "Plan your next project", symbol: "lightbulb", tintName: "yellow")
    ]
}
