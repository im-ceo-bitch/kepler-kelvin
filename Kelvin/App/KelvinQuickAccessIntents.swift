import AppIntents
import SwiftUI
import ActivityKit
#if !KELVIN_WIDGET_EXTENSION
import Combine
#endif

enum KelvinQuickMode: String, AppEnum, Identifiable {
    case chat, password, note
    var id: String { rawValue }
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Kelvin Quick Access mode"
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .chat: "Quick chat", .password: "Save password", .note: "Save private note"
    ]
}

enum KelvinQuickError: Error, LocalizedError {
    case unavailable, protectedInput, connection
    static func rejectExtensionExecution() throws { throw KelvinQuickError.unavailable }
    var errorDescription: String? {
        switch self {
        case .unavailable: return String(localized: "Open Kelvin and try again.")
        case .protectedInput: return String(localized: "Protected entry opens Kelvin.")
        case .connection: return String(localized: "Check the ChatGPT connection first.")
        }
    }
}

#if !KELVIN_WIDGET_EXTENSION
@MainActor final class KelvinQuickAccessRouter: ObservableObject {
    static let shared = KelvinQuickAccessRouter()
    struct Request: Identifiable {
        let id = UUID()
        let mode: KelvinQuickMode
        let account: String
        let created: Date = Date()
    }
    @Published private(set) var pending: Request?
    func request(_ mode: KelvinQuickMode) throws {
        guard let account = KelvinSessionStore.read()?.account.id else { throw KelvinError.denied }
        pending = Request(mode: mode, account: account)
    }
    func consume(account: String) -> KelvinQuickMode? {
        guard let request = pending else { return nil }
        pending = nil
        guard request.account == account, Date().timeIntervalSince(request.created) < 120 else { return nil }
        return request.mode
    }
    func clear() { pending = nil }
}
#endif

// Compiled into both app and WidgetKit target. The extension has no secret access.
struct KelvinQuickAccessIntent: AppIntent {
    static let title: LocalizedStringResource = "Kelvin Quick Access"
    static let description = IntentDescription("Choose a private Kelvin action.")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var supportedModes: IntentModes { .background }
    func perform() async throws -> some IntentResult & ShowsSnippetIntent {
        .result(snippetIntent: KelvinQuickAccessSnippet())
    }
}

struct KelvinQuickAccessSnippet: SnippetIntent {
    static let title: LocalizedStringResource = "Kelvin Quick Access menu"
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    @MainActor func perform() async throws -> some IntentResult & ShowsSnippetView {
        .result(view: KelvinSystemQuickCard())
    }
}

struct KelvinOpenAmbientIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Kelvin assistant"
    static let description = IntentDescription("Open the authenticated Kelvin assistant for chat or protected entry.")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var openAppWhenRun: Bool { true }
    @Parameter(title: "Mode", default: .chat) var mode: KelvinQuickMode
    init() {}
    init(mode: KelvinQuickMode) { self.mode = mode }
    static var parameterSummary: some ParameterSummary { Summary("Open Kelvin in \(\.$mode)") }
    @MainActor func perform() async throws -> some IntentResult {
        #if KELVIN_WIDGET_EXTENSION
        try KelvinQuickError.rejectExtensionExecution() // must be executed by the containing app
        return .result()
        #else
        try KelvinQuickAccessRouter.shared.request(mode)
        return .result()
        #endif
    }
}

// LiveActivityIntent runs in the containing app process, including on iOS 26.
// These actions actually start/end a Live Activity while doing their work.
struct KelvinSystemChatIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Ask Kelvin"
    static let description = IntentDescription("Ask a question. Never enter secrets.")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var supportedModes: IntentModes { .background }
    @Parameter(title: "Question (no secrets)", default: "", requestValueDialog: "Ask a question. Never enter secrets.") var question: String
    static var parameterSummary: some ParameterSummary { Summary("Ask Kelvin \(\.$question)") }
    @MainActor func perform() async throws -> some IntentResult & ShowsSnippetIntent {
        #if KELVIN_WIDGET_EXTENSION
        try KelvinQuickError.rejectExtensionExecution()
        return .result(snippetIntent: KelvinQuickResultSnippet(token: "", saved: false))
        #else
        let identity = try KelvinQuickRuntime.shared.confirmationIdentity()
        let input = question.isEmpty ? try await $question.requestValue("Ask a question. Never enter secrets.") : question
        try KelvinQuickRuntime.shared.checkConfirmationIdentity(identity)
        try await requestConfirmation(actionName: .send, dialog: "Send this question to ChatGPT? Never enter secrets.")
        try KelvinQuickRuntime.shared.checkConfirmationIdentity(identity)
        let activity = await KelvinQuickActivity.begin()
        do {
            let token = try await KelvinQuickRuntime.shared.chat(input, confirmation: identity)
            await KelvinQuickActivity.finish(activity, success: true)
            return .result(snippetIntent: KelvinQuickResultSnippet(token: token, saved: false))
        } catch {
            await KelvinQuickActivity.finish(activity, success: false)
            throw KelvinQuickError.unavailable
        }
        #endif
    }
}

struct KelvinGeneratePasswordIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Generate and save password"
    static let description = IntentDescription("Enter a service name, not a password.")
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    static var supportedModes: IntentModes { .background }
    @Parameter(title: "Service name (no secrets)", default: "", requestValueDialog: "Enter a service name, not a password.") var service: String
    static var parameterSummary: some ParameterSummary { Summary("Generate a password for \(\.$service)") }
    @MainActor func perform() async throws -> some IntentResult & ShowsSnippetIntent {
        #if KELVIN_WIDGET_EXTENSION
        try KelvinQuickError.rejectExtensionExecution()
        return .result(snippetIntent: KelvinQuickResultSnippet(token: "", saved: false))
        #else
        let identity = try KelvinQuickRuntime.shared.confirmationIdentity()
        let input = service.isEmpty ? try await $service.requestValue("Enter a service name, not a password.") : service
        try KelvinQuickRuntime.shared.checkConfirmationIdentity(identity)
        try await requestConfirmation(actionName: .create, dialog: "Create and save a random password in this workspace?")
        try KelvinQuickRuntime.shared.checkConfirmationIdentity(identity)
        let activity = await KelvinQuickActivity.begin()
        do {
            let token = try await KelvinQuickRuntime.shared.generatePassword(title: input, confirmation: identity)
            await KelvinQuickActivity.finish(activity, success: true)
            return .result(snippetIntent: KelvinQuickResultSnippet(token: token, saved: true))
        } catch {
            await KelvinQuickActivity.finish(activity, success: false)
            throw KelvinQuickError.unavailable
        }
        #endif
    }
}

// No password, chat text or account identifier in a snippet parameter.
struct KelvinQuickResultSnippet: SnippetIntent {
    static let title: LocalizedStringResource = "Kelvin result"
    static var isDiscoverable: Bool { false }
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresLocalDeviceAuthentication }
    @Parameter(title: "Result reference") var token: String
    @Parameter(title: "Saved") var saved: Bool
    init() {}
    init(token: String, saved: Bool) { self.token = token; self.saved = saved }
    @MainActor func perform() async throws -> some IntentResult & ShowsSnippetView {
        #if KELVIN_WIDGET_EXTENSION
        let content: String? = nil
        #else
        let content = KelvinQuickRuntime.shared.answer(token, saved: saved)
        #endif
        return .result(view: KelvinSystemResultCard(content: content, saved: saved))
    }
}

struct KelvinSystemAvatar: View {
    @Environment(\.colorScheme) private var scheme
    var size: CGFloat = 36
    var body: some View {
        Image(scheme == .dark ? "KelvinQuickHeroDark" : "KelvinQuickHeroLight")
            .resizable().scaledToFit().frame(width: size, height: size).accessibilityHidden(true)
    }
}

struct KelvinSystemQuickCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                KelvinSystemAvatar(size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Kelvin").font(.headline)
                    Text("How can I help?").font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Button(intent: KelvinSystemChatIntent()) {
                Label("Ask Kelvin", systemImage: "bubble.left.and.bubble.right").frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(intent: KelvinGeneratePasswordIntent()) {
                Label("Generate and save password", systemImage: "key.fill").frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(intent: KelvinOpenAmbientIntent(mode: .password)) {
                Label("Save password", systemImage: "lock.shield").frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(intent: KelvinOpenAmbientIntent(mode: .note)) {
                Label("Save private note", systemImage: "note.text").frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Protected entry opens Kelvin.").font(.caption).foregroundStyle(.secondary)
        }.padding(4).buttonStyle(.bordered).tint(Color(red: 121/255, green: 72/255, blue: 197/255))
    }
}

struct KelvinSystemResultCard: View {
    let content: String?
    let saved: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { KelvinSystemAvatar(); Text("Kelvin").font(.headline) }
            if let content {
                if saved { Label("Saved in Vault", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green) }
                else { Text(content).font(.body).lineLimit(12).privacySensitive() }
            } else { Text("Open Kelvin and try again.").foregroundStyle(.secondary) }
            Button(intent: KelvinOpenAmbientIntent(mode: .chat)) { Label("Continue in Kelvin", systemImage: "arrow.up.forward.app") }
            if !saved {
                Button(intent: KelvinSystemChatIntent()) { Label("Ask another question", systemImage: "bubble.left") }
            }
        }.padding(4).buttonStyle(.bordered)
    }
}

#if !KELVIN_WIDGET_EXTENSION
struct KelvinQuickShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: KelvinQuickAccessIntent(), phrases: ["Open \(.applicationName) Quick Access"], shortTitle: "Quick Access", systemImageName: "sparkles")
        AppShortcut(intent: KelvinOpenAmbientIntent(), phrases: ["Open \(.applicationName) in \(\.$mode)"], shortTitle: "Open assistant", systemImageName: "bubble.left.and.bubble.right")
        AppShortcut(intent: KelvinSystemChatIntent(), phrases: ["Ask \(.applicationName)"], shortTitle: "Ask Kelvin", systemImageName: "bubble.left")
        AppShortcut(intent: KelvinGeneratePasswordIntent(), phrases: ["Generate a password with \(.applicationName)"], shortTitle: "Generate and save password", systemImageName: "key.fill")
    }
}
#endif
