import SwiftUI
import WidgetKit
import ActivityKit
import AppIntents

struct KelvinQuickControl: ControlWidget {
    static let kind = "com.kelvin.ac.quick-control"
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: KelvinQuickAccessIntent()) {
                Label { Text("Kelvin") } icon: { Image("KelvinControlMark") }
            }
        }.displayName("Kelvin Quick Access").description("Kelvin Quick Access")
    }
}

struct KelvinChatControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.kelvin.ac.quick-chat") {
            ControlWidgetButton(action: KelvinSystemChatIntent()) { Label("Ask Kelvin", systemImage: "bubble.left.and.bubble.right") }
        }.displayName("Ask Kelvin").description("Ask a question. Never enter secrets.")
    }
}

struct KelvinPasswordControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.kelvin.ac.quick-password") {
            ControlWidgetButton(action: KelvinOpenAmbientIntent(mode: .password)) { Label("Save password", systemImage: "lock.shield") }
        }.displayName("Save password").description("Protected entry opens Kelvin.")
    }
}

struct KelvinGenerateControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.kelvin.ac.quick-generate") {
            ControlWidgetButton(action: KelvinGeneratePasswordIntent()) { Label("Generate and save password", systemImage: "key.fill") }
        }.displayName("Generate and save password").description("Enter a service name, not a password.")
    }
}

struct KelvinQuickEntry: TimelineEntry { let date: Date }
struct KelvinQuickProvider: TimelineProvider {
    func placeholder(in context: Context) -> KelvinQuickEntry { .init(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (KelvinQuickEntry) -> Void) { completion(.init(date: Date())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<KelvinQuickEntry>) -> Void) { completion(.init(entries: [.init(date: Date())], policy: .never)) }
}
struct KelvinQuickWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "com.kelvin.ac.quick-widget", provider: KelvinQuickProvider()) { _ in
            Button(intent: KelvinQuickAccessIntent()) {
                VStack(spacing: 5) { KelvinSystemAvatar(size: 38); Text("Kelvin").font(.caption.bold()) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }.buttonStyle(.plain).containerBackground(for: .widget) { Color.clear }
        }.configurationDisplayName("Kelvin Quick Access").description("Kelvin Quick Access").supportedFamilies([.systemSmall, .accessoryCircular])
    }
}

struct KelvinQuickLiveActivity: Widget {
    private let accent = Color(red: 121/255, green: 72/255, blue: 197/255)
    private func status(_ state: KelvinQuickActivityAttributes.ContentState, stale: Bool) -> LocalizedStringKey {
        if stale { return "Open Kelvin" }
        switch state.phase { case .working: return "Working…"; case .done: return "Done"; case .failed: return "Open Kelvin" }
    }
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: KelvinQuickActivityAttributes.self) { context in
            HStack(spacing: 12) {
                KelvinSystemAvatar(size: 42)
                VStack(alignment: .leading) { Text("Kelvin").font(.headline); Text(status(context.state, stale: context.isStale)).font(.subheadline) }
                Spacer()
                if context.state.phase == .working && !context.isStale { ProgressView().tint(accent) }
                else if context.state.phase == .done && !context.isStale { Image(systemName: "checkmark.circle.fill").foregroundStyle(accent) }
            }.padding(12).activityBackgroundTint(Color.black).activitySystemActionForegroundColor(.white).foregroundStyle(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { KelvinSystemAvatar(size: 36) }
                DynamicIslandExpandedRegion(.center) { Text("Kelvin").font(.headline) }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(status(context.state, stale: context.isStale)).font(.subheadline)
                        Spacer()
                        Button(intent: KelvinOpenAmbientIntent(mode: .chat)) { Text("Open Kelvin").font(.caption.bold()) }.buttonStyle(.bordered).tint(accent)
                    }
                }
            } compactLeading: { KelvinSystemAvatar(size: 24) }
              compactTrailing: { Image(systemName: context.state.phase == .done ? "checkmark" : "sparkles").foregroundStyle(accent) }
              minimal: { KelvinSystemAvatar(size: 22) }
            .keylineTint(accent)
        }
    }
}

@main struct KelvinQuickWidgetBundle: WidgetBundle {
    var body: some Widget {
        KelvinQuickControl()
        KelvinChatControl()
        KelvinPasswordControl()
        KelvinGenerateControl()
        KelvinQuickWidget()
        KelvinQuickLiveActivity()
    }
}
