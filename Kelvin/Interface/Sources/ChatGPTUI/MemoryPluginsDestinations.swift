import Foundation

public struct MemorySummarySection: Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var text: String
    public init(id: String, title: String, text: String) {
        self.id = id
        self.title = title
        self.text = text
    }
}

/// Fictional, app-owned display data. Refreshing/deleting never touches a real account or memory service.
public struct MemorySummaryPresentationState: Equatable, Sendable {
    public private(set) var sections: [MemorySummarySection]
    public private(set) var isEnabled = true
    public private(set) var updatedLabel = "Updated 10 hours ago"
    public init(sections: [MemorySummarySection] = Self.samples) { self.sections = sections }
    public mutating func refresh() {
        guard isEnabled else { return }
        updatedLabel = "Updated just now"
    }
    public mutating func deleteAndTurnOff() {
        sections = []
        isEnabled = false
        updatedLabel = "Memory is off"
    }
    public static let samples = [
        MemorySummarySection(
            id: "overview", title: "Overview",
            text:
                "You’re Alex Morgan, a designer who enjoys building thoughtful digital products and exploring new creative tools. You’re working on a small personal project while developing your skills through reading, practical experiments, and conversations with other makers. You like to break ambitious ideas into manageable steps and keep a clear record of what you have learned. Your long-term goal is to create useful, approachable experiences that help people in everyday life. Outside your work, you enjoy visiting museums, walking in new neighborhoods, planning weekend trips, and finding time for a good book."
        ),
        MemorySummarySection(
            id: "learning", title: "Education And Learning",
            text:
                "You prefer clear, visual explanations with each intermediate step shown. You often ask for examples before moving on to more advanced concepts. Your current learning plan combines design fundamentals, introductory programming, and practical writing exercises. You find it helpful to revisit a topic over several short sessions and summarize what you learned in your own words. Beyond formal classes, you enjoy independent projects that turn an abstract idea into something you can try and improve."
        ),
        MemorySummarySection(
            id: "preferences", title: "Interests And Preferences",
            text:
                "You appreciate simple layouts, readable typography, and a calm visual style. When planning a new project, you like to compare a few concrete options and choose a small first step. You prefer a useful example over a long list of unfamiliar terms."
        )
    ]
}
