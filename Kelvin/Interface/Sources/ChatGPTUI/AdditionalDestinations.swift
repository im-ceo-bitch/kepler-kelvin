import Foundation

struct SearchFixture: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let category: String
    let detail: String
    var kindLabel: String { category == "Images" ? "Image" : category == "Pages" ? "Page" : "Chat" }
    static func matching(query: String, category: String) -> [SearchFixture] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }
        return samples.filter {
            (category == "All" || $0.category == category)
                && ($0.title + " " + $0.detail).localizedCaseInsensitiveContains(normalized)
        }
    }
    static let samples = [
        SearchFixture(
            id: "design-image", title: "design-reference.jpg", category: "Images",
            detail: "A fictional landscape composition for the design reference collection."),
        SearchFixture(
            id: "design-plan", title: "Design planning", category: "Chats",
            detail: "Let's outline the design milestones for our sample project."),
        SearchFixture(
            id: "design-notes", title: "Design notes", category: "Pages",
            detail: "A sample page about typography, spacing, and interaction design."),
        SearchFixture(
            id: "weekend", title: "Weekend itinerary", category: "Chats",
            detail: "A fictional weekend with a museum visit and a walk in the park.")
    ]
}
/// Front-end task settings only. These records never create a notification or server job.
public struct ScheduledTaskPresentation: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var instructions: String
    public var emoji: String
    public var status: String
    public var notify: Bool
    public var repeatRule: String
    public var interval: Int
    public var time: String
    public var endRepeat: String
    public var endDate: Date
    public init(
        id: UUID = UUID(), title: String = "", instructions: String = "", emoji: String = "⏰",
        status: String = "Active", notify: Bool = true, repeatRule: String = "Daily",
        interval: Int = 1, time: String = "Morning", endRepeat: String = "Never", endDate: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.instructions = instructions
        self.emoji = emoji
        self.status = status
        self.notify = notify
        self.repeatRule = repeatRule
        self.interval = interval
        self.time = time
        self.endRepeat = endRepeat
        self.endDate = endDate
    }
    public var subtitle: String { status == "Active" ? "\(time) · \(repeatRule)" : status }
    public var isValid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (1...31).contains(interval)
    }
    public static let samples = [
        ScheduledTaskPresentation(
            title: "Daily reading roundup", instructions: "Summarize new articles from my sample reading list.",
            emoji: "📰"),
        ScheduledTaskPresentation(
            title: "Weekly project update", instructions: "Review the sample project milestones.", emoji: "💡",
            repeatRule: "Weekly"),
        ScheduledTaskPresentation(
            title: "Five-minute stretch reminder", instructions: "Remind me to stretch.", emoji: "⏰", status: "Paused"),
        ScheduledTaskPresentation(
            title: "Send daily learning digest", instructions: "Review my sample learning notes.", emoji: "🎓",
            status: "Paused"),
        ScheduledTaskPresentation(
            title: "Check project progress", instructions: "Summarize progress in my sample project.", emoji: "📋",
            status: "Paused"),
        ScheduledTaskPresentation(
            title: "Check design event listing", instructions: "Review the sample event schedule.", emoji: "💼",
            status: "Paused"),
        ScheduledTaskPresentation(
            title: "Monitor design updates", instructions: "Find changes in the sample design brief.", emoji: "💼",
            status: "Paused")
    ]
}

/// Owned by ChatState so navigation does not reset created, edited, or deleted tasks.
public struct ScheduledPresentationState: Equatable, Sendable {
    public private(set) var tasks: [ScheduledTaskPresentation]
    public var selectedTab = "Active"
    public init(tasks: [ScheduledTaskPresentation] = ScheduledTaskPresentation.samples) { self.tasks = tasks }
    public var visibleTasks: [ScheduledTaskPresentation] { tasks.filter { $0.status == selectedTab } }
    @discardableResult public mutating func save(_ value: ScheduledTaskPresentation) -> Bool {
        guard value.isValid else { return false }
        var task = value
        task.title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        task.instructions = task.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = tasks.firstIndex(where: { $0.id == task.id }) { tasks[index] = task } else { tasks.append(task) }
        selectedTab = task.status
        return true
    }
    public mutating func delete(id: UUID) { tasks.removeAll { $0.id == id } }
}
