import SwiftUI

@main @MainActor
struct KelvinApp: App {
    @StateObject private var store = KelvinStore()
    @StateObject private var executor = LocalExecutor()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView().environmentObject(store).environmentObject(executor)
                if phase == .background {
                    Color.black.ignoresSafeArea()
                    Text("kelvin.").font(.system(size:42,weight:.semibold)).foregroundStyle(.white)
                }
            }
        }
    }
}

import AppIntents

struct OpenKelvinIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Kelvin"
    static var description = IntentDescription("Open Kelvin to start a conversation.")
    static var openAppWhenRun: Bool = true
    func perform() async throws -> some IntentResult { .result() }
}
struct KelvinShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent:OpenKelvinIntent(),phrases:["Open \(.applicationName)","Talk to \(.applicationName)"],shortTitle:"Open Kelvin",systemImageName:"waveform")
    }
}
