import SwiftUI
import ChatGPTUI
import UIKit

// Design-only primitives. No provider, credential or persistence access.
enum KelvinDesign {
    static let pageInset: CGFloat = 20
    static let radius: CGFloat = 24
    static let smallRadius: CGFloat = 14
    static let target: CGFloat = 44
    static let foreground = Color.primary
    static let surface = Color(uiColor: .secondarySystemBackground)
    static let background = Color(uiColor: .systemBackground)
    static let line = Color(uiColor: .separator).opacity(0.4)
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
        Button(action: action) { KelvinCupertinoIcon(symbol: symbol, size: 19, weight: .medium).frame(minWidth: 28, minHeight: 28) }
            .buttonBorderShape(.circle).controlSize(.large).kelvinGlass(prominent: prominent).accessibilityLabel(label)
    }
}

struct KelvinPrimaryButton: View {
    let title: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { Text(title).font(.headline).multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 36) }.controlSize(.large).kelvinGlass(prominent: true)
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
                Text(status).font(.title2.weight(.medium)).multilineTextAlignment(.center)
                if muted { Label("Microphone off", systemImage: "mic.slash").font(.footnote).foregroundStyle(.secondary) }
                if let transcript, showTranscript {
                    Text(transcript).font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                        .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 16))
                }
                if transcript != nil {
                    Button { showTranscript.toggle() } label: { Label(showTranscript ? "Hide transcript" : "Show transcript", systemImage: "captions.bubble").font(.subheadline) }.frame(minHeight: 44)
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
        self.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
struct KelvinPageTitle: View {
    let title: String
    let subtitle: String
    var body: some View { VStack(alignment: .leading, spacing: 6) { Text(title).font(.largeTitle.weight(.semibold)).tracking(-1); Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }.accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader) }
}
struct KelvinRow: View {
    let title: String
    let subtitle: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) { HStack(spacing: 13) {
            Image(systemName: symbol).font(.title3).frame(width: 42, height: 42).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 4) { Text(title).font(.body.weight(.medium)); Text(subtitle).font(.caption).foregroundStyle(.secondary) }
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
            if !voiceNotice.isEmpty { Text(voiceNotice).font(.footnote).foregroundStyle(.secondary) }
        }.padding(24) }.navigationTitle("Personality").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } } }.onDisappear { preview.close(); voiceKey = "" }.onChange(of: phase) { _, next in if next == .background { voiceKey = ""; preview.close() } }
    }
    private func control(_ title: String, value: Binding<Double>, left: String, right: String) -> some View {
        VStack(alignment: .leading, spacing: 8) { Text(title).font(.headline); Slider(value: value, in: 0...1); HStack { Text(left); Spacer(); Text(right) }.font(.caption).foregroundStyle(.secondary) }
    }
}
