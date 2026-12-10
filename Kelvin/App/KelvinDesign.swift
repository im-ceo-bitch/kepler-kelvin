import SwiftUI
import ChatGPTUI
import UIKit
import Charts

// Design-only primitives. No provider, credential or persistence access.
enum KelvinDesign {
    static let pageInset: CGFloat = 20
    static let radius: CGFloat = 28
    static let smallRadius: CGFloat = 18
    static let target: CGFloat = 44
    static let foreground = adaptive(0x111111, 0xF5F5F5)
    static let surface = adaptive(0xF4F4F4, 0x232323)
    static let background = adaptive(0xFFFFFF, 0x101010)
    static let line = adaptive(0x000000, 0xFFFFFF).opacity(0.10)
    static let cardSurface = surface
    static let dashboardBackground = background
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
    static let accents: [(String, UInt32)] = [("Blue", 0x3067EF), ("Cyan", 0x00B2FD), ("Green", 0x03BB9D), ("Lime", 0xB8D811), ("Yellow", 0xFFCB3C), ("Orange", 0xFF7F67), ("Pink", 0xFF49AE), ("Magenta", 0xDE69DA), ("Purple", 0xA15DFF), ("Red", 0xD71920), ("Black", 0x0D0D0D)]
    static func accent(_ name: String) -> Color {
        guard name != "Black", let rgb = accents.first(where: { $0.0 == name })?.1 else { return foreground }
        return adaptive(rgb, rgb)
    }
    // Primary capsule uses a high-contrast label, even for bright yellow/lime.
    static func accentLabel(_ name: String) -> Color {
        if name == "Black" { return background }
        guard let rgb = accents.first(where: { $0.0 == name })?.1 else { return background }
        let channels = [Double((rgb >> 16) & 255), Double((rgb >> 8) & 255), Double(rgb & 255)].map { v -> Double in
            let c = v / 255; return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * channels[0] + 0.7152 * channels[1] + 0.0722 * channels[2]
        return luminance > 0.179 ? .black : .white
    }
}

struct KelvinMenuActionKey: EnvironmentKey { static let defaultValue: () -> Void = {} }
extension EnvironmentValues {
    var kelvinOpenMenu: () -> Void {
        get { self[KelvinMenuActionKey.self] }
        set { self[KelvinMenuActionKey.self] = newValue }
    }
}
struct KelvinCapsuleAction: ButtonStyle {
    @AppStorage("kelvin.ui.accent") private var accent = "Black"
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity).padding(.horizontal, 16).frame(minHeight: 52)
            .foregroundStyle(KelvinDesign.accentLabel(accent)).background(KelvinDesign.accent(accent), in: Capsule())
            .contentShape(Capsule()).opacity(enabled ? (configuration.isPressed ? 0.78 : 1) : 0.45)
    }
}
struct KelvinWalletCardSurface: ViewModifier {
    var radius: CGFloat = KelvinDesign.radius
    func body(content: Content) -> some View {
        content.background(KelvinDesign.surface, in: ConcentricRectangle(corners: .concentric(minimum: .fixed(radius)), isUniform: true))
            .containerShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

struct KelvinWordmark: View {
    var width: CGFloat = 108
    var body: some View {
        Image("KelvinWordmark").resizable().scaledToFit().frame(width: width)
            .accessibilityLabel("Kelvin")
    }
}

struct KelvinIconButton: View {
    let symbol: String
    let label: String
    var prominent = false
    let action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(minWidth: 28, minHeight: 28) }
            .buttonBorderShape(.circle).controlSize(.large).kelvinGlass(prominent: prominent).accessibilityLabel(LocalizedStringKey(label))
    }
}

struct KelvinPrimaryButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Text(LocalizedStringKey(title)).font(.headline).multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 36) }.buttonStyle(KelvinCapsuleAction())
    }
}

// Native presentation contract for the future voice integration. Not exposed as a
// working feature until the engineering layer supplies a real voice session.
struct KelvinVoiceSurface: View {
    let expression: FormaExpression
    let status: String
    let audioLevel: CGFloat
    let muted: Bool
    let transcript: String?
    let toggleMute: () -> Void
    let end: () -> Void
    let returnToText: () -> Void
    var interrupt: (() -> Void)? = nil
    @State private var showTranscript = false
    init(expression: FormaExpression, status: String, audioLevel: CGFloat, muted: Bool, transcript: String?, toggleMute: @escaping () -> Void, end: @escaping () -> Void, returnToText: @escaping () -> Void, interrupt: (() -> Void)? = nil) {
        self.expression = expression; self.status = status; self.audioLevel = audioLevel; self.muted = muted; self.transcript = transcript
        self.toggleMute = toggleMute; self.end = end; self.returnToText = returnToText; self.interrupt = interrupt
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                KelvinWordmark()
                KelvinPresence(expression: expression, audioLevel: audioLevel).frame(maxWidth: 265)
                Text(LocalizedStringKey(status)).font(.title2.weight(.medium)).multilineTextAlignment(.center)
                if muted { Label("Microphone off", systemImage: "mic.slash").font(.footnote).foregroundStyle(.secondary) }
                if let transcript, showTranscript {
                    Text(transcript).font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                        .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 16))
                }
                if transcript != nil {
                    Button { showTranscript.toggle() } label: { Label(LocalizedStringKey(showTranscript ? "Hide transcript" : "Show transcript"), systemImage: "captions.bubble").font(.subheadline) }.frame(minHeight: 44)
                }
                if let interrupt, expression == .speaking { Button("Interrupt response", action: interrupt).frame(minHeight: 44) }
                HStack(spacing: 24) {
                    KelvinIconButton(symbol: muted ? "mic.slash" : "mic", label: muted ? "Unmute microphone" : "Mute microphone", action: toggleMute)
                    KelvinIconButton(symbol: "xmark", label: "End voice session", prominent: true, action: end)
                    KelvinIconButton(symbol: "keyboard", label: "Continue with text", action: returnToText)
                }.padding(.top, 16)
            }.padding(24).frame(maxWidth: 500).frame(maxWidth: .infinity)
        }.background(KelvinDesign.background)
    }
}

extension KelvinDesign { static let signal = Color(red: 34/255, green: 197/255, blue: 94/255) }

extension View {
    @ViewBuilder func kelvinGlass(prominent: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }
    func kelvinCard() -> some View {
        self.padding(18).frame(maxWidth: .infinity, alignment: .leading).modifier(KelvinWalletCardSurface())
    }
}
struct KelvinPageTitle: View {
    let title: String
    let subtitle: String
    var body: some View { VStack(alignment: .leading, spacing: 6) { Text(LocalizedStringKey(title)).font(.system(.largeTitle, design: .default, weight: .semibold)).tracking(-1.5); Text(LocalizedStringKey(subtitle)).font(.subheadline).foregroundStyle(.secondary) }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader) }
}
struct KelvinRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { HStack(spacing: 13) {
            Image(systemName: symbol).font(.title3).frame(width: 42, height: 42).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 4) { Text(LocalizedStringKey(title)).font(.body.weight(.medium)); Text(LocalizedStringKey(subtitle)).font(.caption).foregroundStyle(.secondary) }
            Spacer(minLength: 6); Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }.frame(minHeight: 56).contentShape(Rectangle()) }.buttonStyle(.plain)
    }
}

@MainActor struct KelvinPersonalityView: View {
    @ObservedObject var state: AppState
    @Environment(\.scenePhase) private var phase
    @State private var voiceKey = ""
    @State private var voiceOptions: [ExpressiveVoice] = []
    @State private var selectedVoice = ""
    @State private var voiceBusy = false
    @State private var voiceNotice = ""
    @Environment(\.dismiss) private var dismiss
    @AppStorage("kelvin.voice.humor") private var humor = 0.55
    @AppStorage("kelvin.voice.warmth") private var warmth = 0.75
    @AppStorage("kelvin.voice.energy") private var energy = 0.45
    @AppStorage("kelvin.voice.language") private var language = "ru-RU"
    @StateObject private var preview = VoiceInput()
    var body: some View {
        NavigationStack { ScrollView { VStack(alignment: .leading, spacing: 24) {
            HStack { KelvinPresence(expression: preview.speaking ? .speaking : .idle).frame(width: 78); KelvinPageTitle(title: "Your voice", subtitle: "The same Kelvin, your style.") }
            Picker("Language", selection: $language) { Text("Русский").tag("ru-RU"); Text("English").tag("en-US"); Text("O‘zbekcha").tag("uz-UZ"); Text("Türkçe").tag("tr-TR") }
            control("Humor", value: $humor, left: "Serious", right: "Playful")
            control("Warmth", value: $warmth, left: "Reserved", right: "Expressive")
            control("Energy", value: $energy, left: "Calm", right: "Energetic")
            KelvinPrimaryButton(title: "Listen to Kelvin") { preview.language = language; preview.speak(language == "ru-RU" ? "Привет! Я рядом. Чем займёмся сегодня?" : language == "tr-TR" ? "Merhaba! Bugün ne yapalım?" : language == "uz-UZ" ? "Salom! Bugun nima qilamiz?" : "Hello! I’m here. What shall we do today?") }
            Button("Restore defaults") { humor = 0.55; warmth = 0.75; energy = 0.45 }.kelvinGlass()
            Text("Native voices depend on the languages installed on your device. Expressiveness is limited by the system voice.").font(.footnote).foregroundStyle(.secondary)
            Divider()
            Text("Expressive voice").font(.title2.weight(.semibold))
            Text("Connect your ElevenLabs account and choose a voice you have permission to use. Private conversations always stay on native speech.").font(.subheadline).foregroundStyle(.secondary)
            if state.expressiveVoiceID != nil { Label("Voice access saved in Vault", systemImage: "checkmark.shield").font(.caption).foregroundStyle(KelvinDesign.signal) }
            Link("Open ElevenLabs account", destination: URL(string: "https://elevenlabs.io/app")!).font(.subheadline)
            SecureField("Voice service access", text: $voiceKey).textInputAutocapitalization(.never).autocorrectionDisabled().textFieldStyle(.roundedBorder).onChange(of: voiceKey) { _, _ in voiceOptions = []; selectedVoice = "" }
            Button("Find my voices") { let key = voiceKey; voiceBusy = true; Task { defer { voiceBusy = false }; do { voiceOptions = try await state.loadExpressiveVoices(key: key); selectedVoice = voiceOptions.first?.id ?? ""; voiceNotice = voiceOptions.isEmpty ? "No voices found." : "Choose your Kelvin voice." } catch { voiceNotice = "Could not verify access." } } }.kelvinGlass().disabled(voiceBusy)
            if !voiceOptions.isEmpty { Picker("Voice", selection: $selectedVoice) { ForEach(voiceOptions) { voice in Text(voice.name).tag(voice.id) } }; KelvinPrimaryButton(title: "Save protected voice access") { let key = voiceKey, id = selectedVoice; voiceBusy = true; Task { defer { voiceBusy = false }; do { try await state.saveExpressiveVoice(key: key, id: id); voiceKey = ""; voiceOptions = []; voiceNotice = "Saved locally. Enable expressive voice in a connected conversation." } catch { voiceNotice = "Access was not saved." } } }.disabled(voiceBusy || selectedVoice.isEmpty) }
            if state.expressiveVoiceID != nil { Button("Disconnect expressive voice", role: .destructive) { Task { do { try await state.removeExpressiveVoice(); voiceNotice = "Disconnected." } catch { voiceNotice = "Unable to remove access." } } }.kelvinGlass().disabled(voiceBusy) }
            if voiceBusy { ProgressView() }
            if !voiceNotice.isEmpty { Text(LocalizedStringKey(voiceNotice)).font(.footnote).foregroundStyle(.secondary) }
        }.padding(24) }.navigationTitle("Personality").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } } }.onDisappear { preview.close(); voiceKey = "" }.onChange(of: phase) { _, next in if next == .background { voiceKey = ""; preview.close() } }
    }
    private func control(_ title: String, value: Binding<Double>, left: String, right: String) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(LocalizedStringKey(title)).font(.headline); Slider(value: value, in: 0...1); HStack { Text(LocalizedStringKey(left)); Spacer(); Text(LocalizedStringKey(right)) }.font(.caption).foregroundStyle(.secondary) }
    }
}

// MARK: - Personal Intelligence OS / Native Foundation
// The dashboard is a projection of the existing workspace, not an additional store.
enum KelvinNativeTab: String, Hashable { case kelvin, tasks, vault, services, you }
enum KelvinNativeRoute: Equatable { case chat, tasks, agents, scheduled, vault, services, monitor, connections, you, settings, plugins, projects, scheduledDetail, task(UUID) }
enum KelvinTaskSection: String, CaseIterable, Hashable { case overview = "Overview", agents = "Agents", scheduled = "Scheduled", history = "History" }
enum KelvinServiceSection: String, CaseIterable, Hashable { case overview = "Overview", monitor = "Monitor", connections = "Connections", models = "Models", skills = "Skills" }

/// Labels remain consistent with the approved design. New explanatory copy supports the
/// system language, independently of the user's chosen voice language.
private func nativeCopy(_ locale: Locale, _ en: String, _ ru: String, _ uz: String) -> String {
    switch locale.language.languageCode?.identifier { case "ru": ru; default: en }
}

private struct KelvinNativeCard<Content: View>: View {
    var dark = false
    var inset: CGFloat = 18
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(inset).frame(maxWidth: .infinity, alignment: .leading)
            .background(dark ? Color(red: 0.105, green: 0.105, blue: 0.115) : KelvinDesign.cardSurface,
                        in: RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous).strokeBorder(dark ? Color.white.opacity(0.08) : KelvinDesign.line, lineWidth: 0.5).allowsHitTesting(false) }
            .environment(\.colorScheme, dark ? .dark : colorScheme)
    }
    @Environment(\.colorScheme) private var colorScheme
}

private struct KelvinNativeTile: View {
    let title: String
    let detail: String
    let symbol: String
    var value: String? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            KelvinNativeCard(inset: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Image(systemName: symbol).font(.system(size: 25, weight: .medium)); Spacer(); Image(systemName: "chevron.up.right").font(.caption2.weight(.medium)).foregroundStyle(.tertiary) }
                    Spacer(minLength: 12)
                    if let value { Text(value).font(.system(.largeTitle, design: .default, weight: .semibold)).monospacedDigit().contentTransition(.numericText()) }
                    Text(LocalizedStringKey(title)).font(.headline).fixedSize(horizontal: false, vertical: true)
                    Text(LocalizedStringKey(detail)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(minHeight: 100, alignment: .leading)
            }
        }.buttonStyle(KelvinCardPressStyle()).accessibilityElement(children: .combine)
    }
}

private struct KelvinCardPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(RoundedRectangle(cornerRadius: KelvinDesign.radius, style: .continuous))
            .opacity(configuration.isPressed ? 0.87 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.982 : 1)
            .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: configuration.isPressed)
    }
}

private struct KelvinNativeGrid<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder var content: Content
    var body: some View {
        LazyVGrid(columns: [GridItem(typeSize.isAccessibilitySize ? .flexible() : .adaptive(minimum: 140), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) { content }
    }
}

private struct KelvinNativeSegments<Option: CaseIterable & RawRepresentable & Hashable>: View where Option.RawValue == String, Option.AllCases: RandomAccessCollection {
    @Binding var selection: Option
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        // Horizontal scrolling preserves readable labels on iPhone 13 mini and at large type sizes.
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                ForEach(Option.allCases, id: \.self) { option in
                    Button { withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) { selection = option } } label: {
                        Text(LocalizedStringKey(option.rawValue)).font(.subheadline.weight(selection == option ? .semibold : .regular))
                            .foregroundStyle(selection == option ? Color.primary : Color.secondary)
                            .padding(.horizontal, 15).frame(minHeight: 44)
                            .background { if selection == option { Capsule().fill(KelvinDesign.cardSurface) } }
                    }.buttonStyle(.plain).accessibilityAddTraits(selection == option ? .isSelected : [])
                }
            }.padding(4)
        }.scrollIndicators(.hidden).background(KelvinDesign.surface, in: Capsule())
            .sensoryFeedback(.selection, trigger: selection)
    }
}

private struct KelvinNativeMenu: View {
    let navigate: (KelvinNativeRoute) -> Void
    @Environment(\.kelvinOpenMenu) private var openMenu
    var body: some View {
        Button(action: openMenu) { Image(systemName: "line.3.horizontal").font(.system(size: 20, weight: .medium)).frame(width: 36, height: 36) }
            .accessibilityLabel("Kelvin navigation")
    }
}

private struct KelvinNativePage<Content: View, Trailing: View>: View {
    let title: String
    let navigate: (KelvinNativeRoute) -> Void
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) { content }
                    .padding(.horizontal, KelvinDesign.pageInset).padding(.top, 8).padding(.bottom, 20)
                    .frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .center)
            }.scrollIndicators(.hidden).background(KelvinDesign.dashboardBackground.ignoresSafeArea())
                .navigationTitle(LocalizedStringKey(title)).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { KelvinNativeMenu(navigate: navigate) }
                    ToolbarItem(placement: .topBarTrailing) { trailing }
                }
        }
    }
}

private struct KelvinNativeStatus: View {
    let title: String
    var active = false
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(active ? KelvinDesign.signal : Color.secondary).frame(width: 7, height: 7)
            Text(LocalizedStringKey(title)).font(.caption.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, 10).padding(.vertical, 7).background(.primary.opacity(0.08), in: Capsule())
    }
}

@MainActor struct KelvinNativeHome: View {
    @ObservedObject var state: AppState
    let active: Bool
    let navigate: (KelvinNativeRoute) -> Void
    var startVoice: () -> Void = {}
    @Environment(\.locale) private var locale
    var body: some View {
        VStack(spacing: 12) {
            KelvinPresence(expression: state.busy ? .thinking : .idle, animated: active)
                .frame(width: 116, height: 116).padding(.top, 8)
            Text(nativeCopy(locale, "Your intelligence.", "Твой интеллект.", "Sening intellekting.")).font(.system(.largeTitle, design: .default, weight: .semibold)).tracking(-1.3).multilineTextAlignment(.center)
            Text(nativeCopy(locale, "What shall we do today?", "Что сегодня сделаем?", "Bugun nima qilamiz?")).font(.subheadline).foregroundStyle(.secondary)
            KelvinNativeGrid {
                KelvinNativeTile(title: "My team", detail: nativeCopy(locale, "AI agents", "AI-сотрудники", "AI agentlar"), symbol: "person.2") { navigate(.agents) }
                KelvinNativeTile(title: "My Mac", detail: nativeCopy(locale, "Personal infrastructure", "Личная инфраструктура", "Shaxsiy infratuzilma"), symbol: "laptopcomputer") { navigate(.monitor) }
            }.padding(.top, 8)
            KelvinRow(title: nativeCopy(locale, "Talk to Kelvin", "Поговорить с Kelvin", "Kelvin bilan gaplashish"), subtitle: nativeCopy(locale, "Voice conversation", "Голосовое общение", "Ovozli suhbat"), symbol: "waveform", action: startVoice)
        }.frame(maxWidth: 560).frame(maxWidth: .infinity)
    }
}

@MainActor struct KelvinNativeTasks: View {
    @ObservedObject var state: AppState
    @Binding var selection: KelvinTaskSection
    let active: Bool
    let navigate: (KelvinNativeRoute) -> Void
    let panel: (KelvinHostSection) -> Void
    @Environment(\.locale) private var locale
    private var activeRemote: [RemoteRun] { state.remoteRuns.filter { [.prepared, .submitting, .running, .stopping].contains($0.phase) } }
    private var activeLocal: [LocalTask] { state.localTasks.filter { [.queued, .running].contains($0.phase) } }
    private var pending: Int { state.localTasks.filter { $0.phase == .awaitingApproval }.count + state.remoteRuns.filter { $0.phase == .uncertain || ($0.phase == .replyReceived && $0.outcomeReview == nil) }.count }
    private var completed: Int { state.localTasks.filter { $0.phase == .succeeded }.count + state.remoteRuns.filter { $0.outcomeReview == .achieved }.count }
    var body: some View {
        KelvinNativePage(title: "Tasks", navigate: navigate) {
            Button { panel(.activity) } label: { Image(systemName: "plus").frame(width: 36, height: 36) }.accessibilityLabel("Task controls")
        } content: {
            KelvinPageTitle(title: "Workspace", subtitle: nativeCopy(locale, "Your tasks and intelligence team.", "Твои задачи и интеллектуальная команда.", "Vazifalaring va intellektual jamoang."))
            KelvinNativeSegments(selection: $selection)
            switch selection {
            case .overview: overview
            case .agents: agents
            case .scheduled: scheduled
            case .history: history
            }
        }
    }
    private var overview: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let task = activeRemote.first {
                hero(title: task.prompt, subtitle: "OpenClaw · \(task.phase.rawValue)", activeWork: true) { navigate(.task(task.id)) }
            } else if let task = activeLocal.first {
                hero(title: task.skill.title, subtitle: "Local · \(task.phase.rawValue)", activeWork: true) { navigate(.task(task.id)) }
            } else if state.activeCount > 0 {
                hero(title: "Kelvin", subtitle: nativeCopy(locale, "Conversation in progress", "Идёт обработка запроса", "So‘rov bajarilmoqda"), activeWork: true) { navigate(.chat) }
            } else {
                hero(title: nativeCopy(locale, "Ready for work.", "Готов к работе.", "Ishga tayyor."), subtitle: nativeCopy(locale, "Start a task on your computer or device.", "Начни задачу на компьютере или устройстве.", "Kompyuter yoki qurilmada vazifa boshlang."), activeWork: false) { panel(.activity) }
            }
            KelvinNativeGrid {
                KelvinNativeTile(title: "In progress", detail: nativeCopy(locale, "Current requests", "Текущие запросы", "Joriy so‘rovlar"), symbol: "waveform.path", value: "\(state.activeCount + activeRemote.count + activeLocal.count)") { selection = .history }
                KelvinNativeTile(title: "Completed", detail: nativeCopy(locale, "Verified work", "Подтверждённая работа", "Tasdiqlangan ish"), symbol: "checkmark.circle", value: "\(completed)") { selection = .history }
            }
            if !activeRemote.isEmpty || !activeLocal.isEmpty {
                Text(nativeCopy(locale, "Currently running", "Выполняются сейчас", "Hozir bajarilmoqda")).font(.title3.weight(.semibold))
                ForEach(activeRemote) { task in KelvinRow(title: String(task.prompt.prefix(110)), subtitle: "OpenClaw · \(task.phase.rawValue)", symbol: "desktopcomputer") { navigate(.task(task.id)) } }
                ForEach(activeLocal) { task in KelvinRow(title: task.skill.title, subtitle: "Local · \(task.phase.rawValue)", symbol: "checklist") { navigate(.task(task.id)) } }
            }
            Text(nativeCopy(locale, "Needs attention", "Нужно внимание", "E’tibor kerak")).font(.title3.weight(.semibold))
            KelvinRow(title: nativeCopy(locale, "Review tasks", "Проверить задачи", "Vazifalarni tekshirish"), subtitle: "\(pending)", symbol: "hand.raised") { panel(.activity) }
            Text(nativeCopy(locale, "Your team", "Твоя команда", "Jamoang")).font(.title3.weight(.semibold))
            Button { selection = .agents } label: {
                KelvinNativeCard { HStack(spacing: 12) { KelvinPresence(animated: false).frame(width: 52, height: 52); VStack(alignment: .leading, spacing: 5) { Text("Kelvin").font(.headline); Text("Chief of Staff").font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "chevron.right").foregroundStyle(.secondary) } }
            }.buttonStyle(KelvinCardPressStyle())
            KelvinRow(title: "Task tools", subtitle: nativeCopy(locale, "Local work and computer tasks", "Локальная работа и задачи компьютера", "Mahalliy va kompyuter vazifalari"), symbol: "checklist") { panel(.activity) }
        }
    }
    private func hero(title: String, subtitle: String, activeWork: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            KelvinNativeCard(dark: true, inset: 21) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack { KelvinNativeStatus(title: activeWork ? "In progress" : "Workspace", active: activeWork); Spacer(); KelvinPresence(expression: activeWork ? .working : .idle, animated: active).frame(width: 56, height: 56) }
                    Text(LocalizedStringKey(title)).font(.title.weight(.semibold)).lineLimit(3)
                    Text(LocalizedStringKey(subtitle)).font(.subheadline).foregroundStyle(.secondary)
                    HStack { Text(nativeCopy(locale, "Open work", "Открыть работу", "Ishni ochish")).font(.footnote.weight(.medium)); Spacer(); Image(systemName: "arrow.up.right") }
                }.foregroundStyle(.white)
            }
        }.buttonStyle(KelvinCardPressStyle())
    }
    private var agents: some View {
        VStack(alignment: .leading, spacing: 14) {
            KelvinNativeCard(dark: true, inset: 20) {
                HStack(spacing: 14) { KelvinPresence(animated: active).frame(width: 78, height: 78); VStack(alignment: .leading, spacing: 6) { Text("Kelvin").font(.title2.weight(.semibold)); Text("Chief of Staff").font(.subheadline).foregroundStyle(.secondary) }; Spacer() }.foregroundStyle(.white)
            }
            if let workspace = state.workspace {
                KelvinNativeAgents(workspace: workspace, active: active && selection == .agents, engine: state).id(workspace)
            } else { Text("Select a workspace to connect your team.").foregroundStyle(.secondary) }
        }
    }
    private var scheduled: some View {
        VStack(alignment: .leading, spacing: 14) {
            KelvinNativeCard(dark: true, inset: 22) { VStack(alignment: .leading, spacing: 14) { Image(systemName: "clock").font(.largeTitle); Text("Automations").font(.largeTitle.weight(.semibold)); Text(nativeCopy(locale, "Recurring work and schedules.", "Повторяющиеся задачи и расписание.", "Takrorlanuvchi ishlar va jadval.")).foregroundStyle(.secondary) }.foregroundStyle(.white) }
            Text(nativeCopy(locale, "Recurring execution is not connected to this build. Opening the schedule does not create a background job.", "Исполнение по расписанию в этой сборке не подключено. Открытие расписания не создаёт фоновую задачу.", "Takroriy bajarish ulanmagan. Jadvalni ochish fon vazifasini yaratmaydi.")).font(.footnote).foregroundStyle(.secondary)
            KelvinRow(title: "Scheduled", subtitle: nativeCopy(locale, "Open schedule interface", "Открыть интерфейс расписания", "Jadval interfeysini ochish"), symbol: "calendar") { navigate(.scheduledDetail) }
            KelvinRow(title: "Task tools", subtitle: "Local skills", symbol: "checklist") { panel(.tasks) }
        }
    }
    private var history: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(nativeCopy(locale, "Recent work", "Недавняя работа", "So‘nggi ishlar")).font(.title3.weight(.semibold))
            if state.localTasks.isEmpty && state.remoteRuns.isEmpty { Text(nativeCopy(locale, "No recorded tasks in this workspace.", "В этом пространстве пока нет задач.", "Bu ish joyida hali vazifa yo‘q.")).foregroundStyle(.secondary).padding(.vertical, 12) }
            ForEach(state.remoteRuns) { task in KelvinRow(title: String(task.prompt.prefix(110)), subtitle: "OpenClaw · \(task.phase.rawValue)", symbol: "desktopcomputer") { navigate(.task(task.id)) } }
            ForEach(state.localTasks) { task in KelvinRow(title: task.skill.title, subtitle: "Local · \(task.phase.rawValue)", symbol: "checklist") { navigate(.task(task.id)) } }
            KelvinRow(title: "Conversation activity", subtitle: nativeCopy(locale, "Open full work journal", "Открыть полный журнал", "To‘liq jurnalni ochish"), symbol: "clock.arrow.circlepath") { panel(.activity) }
        }
    }
}

@MainActor struct KelvinNativeServices: View {
    @ObservedObject var state: AppState
    @Binding var selection: KelvinServiceSection
    let active: Bool
    let navigate: (KelvinNativeRoute) -> Void
    let panel: (KelvinHostSection) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @State private var snapshot: KelvinMonitorSnapshot?
    @State private var snapshotWorkspace: UUID?
    @State private var connection: KelvinAgentsConnection?
    @State private var status = "Not checked"
    @State private var monitorSection: KelvinMonitorSection = .overview
    @State private var samples: [KelvinMonitorSnapshot] = []
    @State private var events: [KelvinMonitorEvent] = []
    @State private var refreshID = UUID()
    private var current: KelvinMonitorSnapshot? { active && phase == .active && snapshotWorkspace == state.workspace ? snapshot : nil }
    private var online: Bool { current != nil && status == "Connected" }
    private var taskID: String { "\(state.workspace?.uuidString ?? "none")|\(active)|\(phase == .active)|\(selection.rawValue)|\(refreshID)" }

    var body: some View {
        KelvinNativePage(title: "Services", navigate: navigate) {
            Button { panel(.connections) } label: { Image(systemName: "plus").frame(width: 36, height: 36) }.accessibilityLabel("Configure connection")
        } content: {
            KelvinPageTitle(title: "Services", subtitle: nativeCopy(locale, "Your personal infrastructure.", "Твоя персональная инфраструктура.", "Shaxsiy infratuzilmang."))
            KelvinNativeSegments(selection: $selection)
            switch selection {
            case .overview:
                computerCard
                KelvinNativeGrid {
                    KelvinNativeTile(title: "AI Models", detail: "Kelvin · Providers", symbol: "brain") { selection = .models }
                    KelvinNativeTile(title: "Agents", detail: "My team", symbol: "person.2") { navigate(.agents) }
                    KelvinNativeTile(title: "Connections", detail: "Services & access", symbol: "link") { selection = .connections }
                    KelvinNativeTile(title: "Skills", detail: "Instant Learning", symbol: "sparkles") { selection = .skills }
                }
            case .monitor:
                computerCard
                KelvinNativeSegments(selection: $monitorSection)
                monitorContent
                Button("Refresh", systemImage: "arrow.clockwise") { refreshID = UUID() }.buttonStyle(.bordered)
                KelvinRow(title: "Private Mac connection", subtitle: "Manage dedicated Studio pairing in Agents", symbol: "link") { navigate(.agents) }
                KelvinRow(title: "Runtime activity", subtitle: "OpenClaw · Tasks", symbol: "waveform.path") { navigate(.tasks) }
            case .connections:
                KelvinNativeCard(dark: true, inset: 22) { VStack(alignment: .leading, spacing: 12) { Image(systemName: "link").font(.largeTitle); Text("Connected world.").font(.title.weight(.semibold)); Text("Services & permissions").foregroundStyle(.secondary) }.foregroundStyle(.white) }
                KelvinRow(title: "Mac Studio", subtitle: online ? "Verified during this session" : "Pair in Agents · not currently verified", symbol: "desktopcomputer") { navigate(.agents) }
                KelvinRow(title: "OpenClaw", subtitle: "Gateway configuration", symbol: "link") { panel(.connections) }
                KelvinRow(title: "Telegram", subtitle: state.telegramRunning ? "Listening on this device" : (state.telegramPaired ? "Paired · not listening" : "Bot connections"), symbol: "paperplane") { panel(.providers) }
                KelvinRow(title: "Browser", subtitle: "Web access", symbol: "globe") { panel(.browser) }
                KelvinRow(title: "Plugins", subtitle: "Available integrations", symbol: "puzzlepiece.extension") { navigate(.plugins) }
            case .models:
                KelvinNativeCard { VStack(alignment: .leading, spacing: 12) { KelvinPresence(animated: false).frame(width: 62, height: 62); Text("Kelvin Basic").font(.title2.weight(.semibold)); Text(LocalizedStringKey(state.hasConversationalBasic ? "Local intelligence available" : "Local model setup required")).font(.subheadline).foregroundStyle(.secondary); KelvinPrimaryButton(title: "Manage models") { panel(.providers) } } }
                KelvinRow(title: "AI providers", subtitle: "Existing models and credentials", symbol: "brain") { panel(.providers) }
            case .skills:
                KelvinNativeCard { VStack(alignment: .leading, spacing: 14) { Image(systemName: "sparkles").font(.largeTitle); Text("Instant Learning").font(.title2.weight(.semibold)); Text(nativeCopy(locale, "Teach Kelvin and manage existing skills.", "Обучай Kelvin и управляй навыками.", "Kelvin’ga o‘rgating va ko‘nikmalarni boshqaring.")).foregroundStyle(.secondary); KelvinPrimaryButton(title: "Open skill tools") { panel(.tasks) } } }
                if let ledger = state.skillLedger, ledger.workspaceID == state.workspace {
                    KelvinNativeGrid {
                        KelvinNativeTile(title: "Active skills", detail: "Learned workflows", symbol: "sparkles", value: "\(ledger.revisions.filter { $0.status == .active }.count)") { panel(.tasks) }
                        KelvinNativeTile(title: "Candidates", detail: "Review before activation", symbol: "checkmark.seal", value: "\(ledger.revisions.filter { $0.status == .candidate }.count)") { panel(.tasks) }
                    }
                    ForEach(ledger.revisions.filter { $0.status == .active || $0.status == .candidate }) { revision in
                        KelvinRow(title: revision.plan.name, subtitle: "v\(revision.version) · \(revision.status.rawValue)", symbol: "sparkles") { panel(.tasks) }
                    }
                } else { Text("Learning journal unavailable").font(.caption).foregroundStyle(.secondary) }
                KelvinRow(title: "Local tasks", subtitle: "Existing deterministic tools", symbol: "checklist") { panel(.tasks) }
            }
        }.task(id: taskID) { await poll() }
    }
    private func poll() async {
        guard active, phase == .active, [.overview, .monitor].contains(selection), let workspace = state.workspace else {
            snapshot = nil; snapshotWorkspace = nil; connection = nil; samples = []; events = []; status = "Not checked"; return
        }
        if snapshotWorkspace != workspace { snapshot = nil; samples = []; events = []; snapshotWorkspace = workspace; connection = nil; status = "Checking" }
        while !Task.isCancelled {
            guard state.workspace == workspace, active, phase == .active else { return }
            guard let saved = KelvinAgentsKeychain.load(workspace) else { snapshot = nil; samples = []; events = []; connection = nil; status = "Pair Mac in Agents"; return }
            if saved != connection { snapshot = nil; samples = []; events = []; connection = saved; status = "Checking" }
            let api = KelvinAgentsAPI(saved)
            do {
                let raw = try await api.call("monitor-snapshot")
                let value = try JSONDecoder().decode(KelvinMonitorSnapshot.self, from: JSONSerialization.data(withJSONObject: raw))
                try Task.checkCancellation()
                guard state.workspace == workspace, active, phase == .active, KelvinAgentsKeychain.load(workspace) == saved else { return }
                guard value.version == 1, value.sampledAt.isFinite else { throw KelvinAgentsFailure(message: "Unsupported monitor response") }
                snapshot = value
                if samples.last?.sampledAt != value.sampledAt { samples.append(value); samples = Array(samples.suffix(60)) }
                updateStatus("Connected")
            } catch is CancellationError { return }
            catch {
                guard !Task.isCancelled, state.workspace == workspace, KelvinAgentsKeychain.load(workspace) == saved else { return }
                if error is KelvinAgentsFailure || error is DecodingError { snapshot = nil; samples = []; events = []; updateStatus("Unavailable · check pairing / runtime") }
                else { updateStatus("Offline / unavailable") }
            }
            do { try await Task.sleep(for: .seconds(selection == .overview ? 30 : 20)) } catch { return }
        }
    }
    private func updateStatus(_ value: String) {
        if status != value { events.append(.init(date: Date(), label: value)); events = Array(events.suffix(30)) }; status = value
    }
    private var computerCard: some View {
        Button { if selection != .monitor { selection = .monitor } else { navigate(.agents) } } label: {
            KelvinNativeCard(dark: true, inset: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack { KelvinNativeStatus(title: status, active: online); Spacer(); Image(systemName: "laptopcomputer").font(.system(size: 24, weight: .regular)) }
                    Text("My Mac").font(.title.weight(.semibold)).tracking(-0.7)
                    Text(current?.model ?? "Kelvin local infrastructure").font(.subheadline).foregroundStyle(.secondary)
                    KelvinMacIllustration().frame(height: 106).frame(maxWidth: .infinity).accessibilityHidden(true)
                    HStack(alignment: .top) {
                        metric("CPU", percent(current?.cpu)); Spacer(); metric("Memory", bytes(current?.memoryOccupied)); Spacer(); metric("Uptime", uptime(current?.uptime))
                    }
                    if let value = current { Text("Sample: \(Date(timeIntervalSince1970: value.sampledAt).formatted(date: .abbreviated, time: .standard))").font(.caption).foregroundStyle(.secondary) }
                    if current != nil && !online { Text("Last available sample · not live").font(.caption).foregroundStyle(.secondary) }
                }.foregroundStyle(.white)
            }
        }.buttonStyle(KelvinCardPressStyle())
    }
    private func metric(_ title: String, _ value: String) -> some View { VStack(alignment: .leading, spacing: 5) { Text(value).font(.title2.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1); Text(LocalizedStringKey(title)).font(.caption).foregroundStyle(.secondary) } }
    private func bytes(_ value: Int64?) -> String { value.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .memory) } ?? "—" }
    private func percent(_ value: Double?) -> String { value.map { String(format: "%.1f%%", $0) } ?? "—" }
    private func uptime(_ value: Int64?) -> String { guard let value else { return "—" }; return "\(value / 86400)d \((value % 86400) / 3600)h" }
    private func metricCard(_ title: String, _ value: String, _ symbol: String, detail: String, ratio: Double? = nil) -> some View {
        KelvinNativeCard(inset: 16) { VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 24, weight: .regular))
            Text(value).font(.title.weight(.semibold)).monospacedDigit().minimumScaleFactor(0.55).lineLimit(1)
            Text(LocalizedStringKey(title)).font(.headline); Text(LocalizedStringKey(detail)).font(.caption).foregroundStyle(.secondary)
            if let ratio { ProgressView(value: max(0, min(1, ratio))).tint(.primary) }
        }.frame(minHeight: 120, alignment: .leading) }
    }
    private var performance: some View {
        KelvinNativeGrid {
            metricCard("CPU", percent(current?.cpu), "cpu", detail: "Host CPU busy", ratio: current?.cpu.map { $0 / 100 })
            metricCard("Memory", bytes(current?.memoryOccupied), "memorychip", detail: "Occupied (incl. reclaimable) · " + bytes(current?.memoryTotal), ratio: current?.memoryRatio)
            metricCard("Swap", bytes(current?.swapUsed), "waveform.path", detail: "Used swap")
            metricCard("Temperature", "—", "thermometer", detail: "No supported sensor source")
        }
    }
    @ViewBuilder private var monitorContent: some View {
        switch monitorSection {
        case .overview:
            performance
            metricCard("Storage", bytes(current?.disk?.free), "internaldrive", detail: "Free on Studio volume", ratio: current?.disk?.ratio)
            KelvinNativeCard { VStack(alignment: .leading, spacing: 10) { Text("Runtime").font(.headline); Text(LocalizedStringKey(online ? "Studio HTTPS responding" : "Studio status unverified")); Text("Backend: \(current?.backend ?? "—")").foregroundStyle(.secondary); Text(current?.workerWatching.map { $0 ? "Engineering worker lock held" : "Engineering worker not watching" } ?? "Engineering worker status unavailable").font(.caption).foregroundStyle(.secondary); Text("OpenClaw and tunnel health are not inferred from process names.").font(.caption).foregroundStyle(.secondary) } }
        case .performance:
            performance
            KelvinNativeCard { VStack(alignment: .leading, spacing: 12) {
                Text("CPU · this session").font(.headline)
                if samples.filter({ $0.cpu != nil }).count > 1 {
                    Chart { ForEach(samples, id: \.sampledAt) { sample in if let cpu = sample.cpu { LineMark(x: .value("Time", Date(timeIntervalSince1970: sample.sampledAt)), y: .value("CPU %", cpu)).foregroundStyle(Color.primary) } } }.chartYScale(domain: 0.0...100.0).frame(height: 150)
                } else { Text("Waiting for multiple real samples").font(.caption).foregroundStyle(.secondary) }
            } }
        case .processes:
            Text("Top 20 by CPU · RSS · process names only").font(.caption).foregroundStyle(.secondary)
            if let current, !current.processes.isEmpty { ForEach(current.processes) { process in KelvinNativeCard(inset: 14) { HStack { VStack(alignment: .leading, spacing: 4) { Text(process.name).font(.headline).lineLimit(1); Text("PID \(process.pid) · RSS \(bytes(process.rss))").font(.caption).foregroundStyle(.secondary) }; Spacer(); Text(percent(process.cpu)).monospacedDigit() } } } }
            else { Text("No process sample available").foregroundStyle(.secondary) }
        case .network:
            Text("Interface counters since interface start; no IP addresses or packet contents").font(.caption).foregroundStyle(.secondary)
            if let current, !current.network.isEmpty { ForEach(current.network) { item in KelvinNativeCard { VStack(alignment: .leading, spacing: 8) { Text(item.name).font(.headline); HStack { metric("Received", bytes(item.received)); Spacer(); metric("Sent", bytes(item.sent)) } } } } }
            else { Text("No network sample available").foregroundStyle(.secondary) }
        case .storage:
            KelvinNativeGrid { metricCard("Free", bytes(current?.disk?.free), "internaldrive", detail: "Available on Studio volume"); metricCard("Used", bytes(current?.disk?.used), "externaldrive", detail: "Volume usage", ratio: current?.disk?.ratio) }
            Text("Total: \(bytes(current?.disk?.total))").font(.subheadline).foregroundStyle(.secondary)
        case .activity:
            Text("Monitor connection events in this session").font(.caption).foregroundStyle(.secondary)
            if events.isEmpty { Text("No events recorded").foregroundStyle(.secondary) }
            ForEach(events.reversed()) { event in KelvinNativeCard(inset: 14) { VStack(alignment: .leading, spacing: 5) { Text(event.label).font(.headline); Text(event.date, style: .time).font(.caption).foregroundStyle(.secondary) } } }
        }
    }
}

private enum KelvinMonitorSection: String, CaseIterable, Hashable { case overview = "Overview", performance = "Performance", processes = "Processes", network = "Network", storage = "Storage", activity = "Activity" }
private struct KelvinMonitorEvent: Identifiable { let id = UUID(); let date: Date; let label: String }
private struct KelvinMonitorSnapshot: Decodable {
    struct Disk: Decodable { let total: Int64; let free: Int64; let used: Int64; var ratio: Double? { total > 0 ? Double(used) / Double(total) : nil } }
    struct Process: Decodable, Identifiable { let pid: Int; let name: String; let cpu: Double; let rss: Int64; var id: Int { pid } }
    struct Network: Decodable, Identifiable { let name: String; let received: Int64; let sent: Int64; var id: String { name } }
    let version: Int; let sampledAt: Double; let model: String?; let cpu: Double?; let memoryTotal: Int64?; let memoryOccupied: Int64?; let swapUsed: Int64?; let uptime: Int64?; let disk: Disk?; let processes: [Process]; let network: [Network]; let backend: String; let workerWatching: Bool?
    var memoryRatio: Double? { guard let total = memoryTotal, total > 0, let used = memoryOccupied else { return nil }; return Double(used) / Double(total) }
}

private struct KelvinMacIllustration: View {
    var body: some View {
        // Native vector illustration, never a web or raster mockup.
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(Color(white: 0.36))
                RoundedRectangle(cornerRadius: 4).fill(Color.black).padding(5)
                KelvinPresence(animated: false).frame(width: 56, height: 56)
            }.frame(width: 158, height: 91)
            UnevenRoundedRectangle(bottomLeadingRadius: 7, bottomTrailingRadius: 7).fill(Color(white: 0.54)).frame(width: 194, height: 8)
        }
    }
}

@MainActor struct KelvinNativeYou: View {
    @ObservedObject var state: AppState
    @Bindable var ui: ChatState
    let active: Bool
    let navigate: (KelvinNativeRoute) -> Void
    let panel: (KelvinHostSection) -> Void
    @Environment(\.locale) private var locale
    @AppStorage("kelvin.ui.profile.displayName") private var displayName = ""
    @State private var editingProfile = false
    @State private var draftName = ""
    @State private var businessLink = false
    var body: some View {
        KelvinNativePage(title: "You", navigate: navigate) {
            Button { navigate(.settings) } label: { Image(systemName: "gearshape").frame(width: 36, height: 36) }.accessibilityLabel("Settings")
        } content: {
            KelvinPageTitle(title: "You", subtitle: nativeCopy(locale, "Your world. Your rules.", "Твой мир. Твои правила.", "Sening dunyong. Sening qoidalaring."))
            Button { draftName = displayName; editingProfile = true } label: {
                KelvinNativeCard(inset: 20) {
                    VStack(alignment: .leading, spacing: 15) {
                        HStack { ZStack { Circle().fill(KelvinDesign.surface); if displayName.isEmpty { Image(systemName: "person.crop.circle.fill").font(.system(size: 32, weight: .light)) } else { Text(String(displayName.prefix(1)).uppercased()).font(.largeTitle.weight(.semibold)) } }.frame(width: 74, height: 74); Spacer(); Image(systemName: "square.and.pencil").foregroundStyle(.secondary) }
                        Text(displayName.isEmpty ? nativeCopy(locale, "My profile", "Мой профиль", "Profilim") : displayName).font(.title.weight(.semibold)).lineLimit(2)
                        Text("Kelvin Personal").font(.subheadline).foregroundStyle(.secondary)
                        Divider()
                        HStack { Text(nativeCopy(locale, "Local profile", "Личный профиль на устройстве", "Qurilmadagi profil")).font(.footnote); Spacer(); Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary) }
                    }
                }
            }.buttonStyle(KelvinCardPressStyle())
            Text(nativeCopy(locale, "My intelligence", "Мой интеллект", "Mening intellektim")).font(.title3.weight(.semibold))
            Button { panel(.personality) } label: {
                KelvinNativeCard(dark: true, inset: 22) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack { KelvinNativeStatus(title: "My Kelvin"); Spacer(); Image(systemName: "slider.horizontal.3") }
                        KelvinPresence(expression: state.busy ? .thinking : .idle, animated: active).frame(width: 136, height: 136).frame(maxWidth: .infinity).padding(.vertical, 10)
                        Text("kelvin.").font(.system(.largeTitle, design: .default, weight: .semibold)).tracking(-1.2)
                        Text(nativeCopy(locale, "Your personal intelligence.", "Твой персональный интеллект.", "Shaxsiy intellekting.")).font(.subheadline).foregroundStyle(.secondary)
                        HStack(spacing: 8) { ForEach(["Voice", "Personality", "Memory"], id: \.self) { Text(LocalizedStringKey($0)).font(.caption.weight(.medium)).padding(.horizontal, 9).padding(.vertical, 7).background(.white.opacity(0.09), in: Capsule()) } }
                    }.foregroundStyle(.white)
                }
            }.buttonStyle(KelvinCardPressStyle())
            KelvinNativeGrid {
                KelvinNativeTile(title: "Memory", detail: "\(state.memories.filter { $0.workspaceID == state.workspace && !$0.confirmed }.count) awaiting review", symbol: "brain", value: state.workspace.map { workspace in "\(state.memories.filter { $0.workspaceID == workspace && $0.confirmed }.count)" }) { panel(.memory) }
                KelvinNativeTile(title: "Instant Learning", detail: "Active skills", symbol: "sparkles", value: state.skillLedger.flatMap { ledger in ledger.workspaceID == state.workspace ? "\(ledger.revisions.filter { $0.status == .active }.count)" : nil }) { panel(.tasks) }
                KelvinNativeTile(title: "Appearance", detail: ui.appearance, symbol: "circle.lefthalf.filled") { navigate(.settings) }
                KelvinNativeTile(title: "Privacy", detail: "Access & data", symbol: "shield.lefthalf.filled") { panel(.account) }
            }
            KelvinRow(title: "iUmrah Business", subtitle: "Link an independent business session", symbol: "briefcase") { businessLink = true }
            KelvinRow(title: "Account & privacy", subtitle: nativeCopy(locale, "Existing account controls and settings", "Настройки аккаунта и безопасности", "Hisob va xavfsizlik sozlamalari"), symbol: "person.crop.circle") { panel(.account) }
            KelvinRow(title: "Voice", subtitle: "Language & personality", symbol: "waveform") { panel(.personality) }
        }.sheet(isPresented: $businessLink) { KelvinBusinessPairSheet(state: state) }
        .sheet(isPresented: $editingProfile) {
            NavigationStack {
                Form { Section("Local profile") { TextField("Display name", text: $draftName).textContentType(.name); Text("This changes the name shown on this device only. It does not modify a provider account.").font(.footnote).foregroundStyle(.secondary) } }
                    .navigationTitle("My profile").navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editingProfile = false } }; ToolbarItem(placement: .confirmationAction) { Button("Save") { displayName = String(draftName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)); editingProfile = false } } }
            }.presentationDetents([.medium, .large])
        }
    }
}

@MainActor struct KelvinNativeVault: View {
    @ObservedObject var state: AppState
    let navigate: (KelvinNativeRoute) -> Void
    let panel: (KelvinHostSection) -> Void
    @Environment(\.locale) private var locale
    @State private var storagePresented = false
    @State private var chatFocused = false
    @State private var chatKeyboardVisible = false
    var body: some View {
        NavigationStack {
            KelvinVaultChat(state: state, focused: $chatFocused, keyboardVisibilityChanged: { chatKeyboardVisible = $0 })
                .id(state.workspace)
                .toolbar(chatFocused || chatKeyboardVisible ? .hidden : .automatic, for: .tabBar)
                .navigationTitle("Vault").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { KelvinNativeMenu(navigate: navigate) }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { chatFocused = false; storagePresented = true } label: { Image(systemName: "key.horizontal").frame(width: 36, height: 36) }.accessibilityLabel("Open private Vault storage")
                    }
                }
                .navigationDestination(isPresented: $storagePresented) {
                    storagePage.toolbar(.hidden, for: .tabBar)
                }
        }
        .onChange(of: state.workspace) { _, _ in storagePresented = false }
    }
    private var storagePage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
            KelvinPageTitle(title: "Vault", subtitle: nativeCopy(locale, "Only yours. Always protected.", "Только твоё. Всегда под защитой.", "Faqat seniki. Har doim himoyalangan."))
            if let workspace = state.workspace {
                VaultItemSections(state: state, workspace: workspace).id(workspace)
            } else { Text("Local storage is unavailable.").font(.subheadline).foregroundStyle(.secondary) }
            KelvinNativeGrid {
                KelvinNativeTile(title: "AI Access", detail: "Saved model access", symbol: "key.horizontal") { panel(.vaultAccess) }
                KelvinNativeTile(title: "Permissions", detail: "Privacy & data", symbol: "shield.lefthalf.filled") { panel(.account) }
            }
            }.padding(.horizontal, KelvinDesign.pageInset).padding(.top, 8).padding(.bottom, 20)
                .frame(maxWidth: 720).frame(maxWidth: .infinity, alignment: .center)
        }.scrollIndicators(.hidden).background(KelvinDesign.dashboardBackground.ignoresSafeArea())
            .navigationTitle("Vault").navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor private struct KelvinBusinessPairSheet: View {
    @ObservedObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var pair: BusinessPairCode?
    @State private var busy = false
    @State private var notice = ""
    @State private var revoke = false
    @State private var work: Task<Void, Never>?
    var body: some View {
        NavigationStack {
            Form {
                Section("iUmrah Business") {
                    Text("Link the same Kelvin account using a single-use code valid for up to five minutes. This grants account verification only, not access to personal memory, Vault or runtime tools.")
                    Button("Create connection code") { run(issue: true) }.disabled(busy)
                    if let pair {
                        Text(pair.code).font(.system(.footnote, design: .monospaced)).textSelection(.enabled).privacySensitive()
                        Text("Expires: \(Date(timeIntervalSince1970: Double(pair.expiresAt)/1000).formatted(date:.omitted,time:.shortened))").font(.caption)
                        Button("Copy code") { UIPasteboard.general.setItems([["public.utf8-plain-text":pair.code]],options:[.localOnly:true,.expirationDate:Date(timeIntervalSince1970:Double(pair.expiresAt)/1000)]) }
                    }
                    Button("Revoke all business links", role: .destructive) { revoke = true }.disabled(busy)
                    if busy { ProgressView() }; if !notice.isEmpty { Text(LocalizedStringKey(notice)).font(.footnote).foregroundStyle(.secondary) }
                }
            }.navigationTitle("Kelvin Account").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("Done") { dismiss() } } }
                .confirmationDialog("Revoke business connections?",isPresented:$revoke) { Button("Revoke",role:.destructive) { run(issue:false) } }
        }.onDisappear { work?.cancel(); pair = nil }
        .onChange(of: state.workspace) { _, _ in work?.cancel(); pair = nil; dismiss() }
        .onChange(of: phase) { _, value in if value == .background { work?.cancel(); pair = nil } }
    }
    private func run(issue: Bool) {
        guard !busy else { return }; busy = true; pair = nil; notice = ""
        work = Task {
            defer { busy = false }
            do {
                if issue { let value = try await state.businessPairCode(); try Task.checkCancellation(); pair = value }
                else { try await state.revokeBusinessClients(); try Task.checkCancellation(); notice = "Business access revoked." }
            } catch is CancellationError {} catch { notice = "Connection unavailable. Verify your provisioned account at api.kelvin.ac and deploy the updated backend." }
        }
    }
}
