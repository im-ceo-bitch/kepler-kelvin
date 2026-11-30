import SwiftUI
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
        Button(action: action) { Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(minWidth: 28, minHeight: 28) }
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

// Approved Forma F01, geometry in a 240 × 240 coordinate space.
struct FormaSilhouette: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: 120, y: 25))
        p.addCurve(to: CGPoint(x: 211, y: 122), control1: CGPoint(x: 171, y: 25), control2: CGPoint(x: 211, y: 64))
        p.addCurve(to: CGPoint(x: 120, y: 215), control1: CGPoint(x: 211, y: 181), control2: CGPoint(x: 171, y: 215))
        p.addCurve(to: CGPoint(x: 29, y: 122), control1: CGPoint(x: 69, y: 215), control2: CGPoint(x: 29, y: 181))
        p.addCurve(to: CGPoint(x: 120, y: 25), control1: CGPoint(x: 29, y: 64), control2: CGPoint(x: 69, y: 25))
        p.closeSubpath()
        let size = min(rect.width, rect.height), scale = size / 240
        return p.applying(CGAffineTransform(scaleX: scale, y: scale))
            .applying(CGAffineTransform(translationX: rect.midX - size / 2, y: rect.midY - size / 2))
    }
}

enum FormaExpression: String, CaseIterable {
    case idle, listening, understanding, thinking, speaking, working, searching, excited, curious, confused, concerned, success, error, confirmation, sleep, offline
    // Base dimensions before approved 1.33 scaling; centers always 71 units apart.
    var eyes: (CGFloat, CGFloat, CGFloat, CGFloat) {
        switch self {
        case .idle: return (20,44,20,44)
        case .listening: return (26,51,26,51)
        case .understanding: return (25,23,25,23)
        case .thinking: return (16,30,16,30)
        case .speaking: return (22,43,22,43)
        case .working: return (18,32,18,32)
        case .searching: return (20,36,20,36)
        case .excited: return (30,58,30,58)
        case .curious: return (18,30,27,55)
        case .confused: return (26,13,19,38)
        case .concerned: return (25,17,25,17)
        case .success: return (32,12,32,12)
        case .error: return (25,9,25,9)
        case .confirmation: return (23,39,23,39)
        case .sleep: return (25,3,25,3)
        case .offline: return (11,11,11,11)
        }
    }
}

// Success uses a brief curved eye expression; the approved idle geometry is unchanged.
private struct FormaEye: Shape {
    var smile: CGFloat
    var animatableData: CGFloat { get { smile } set { smile = newValue } }
    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        guard w > 0, h > 0 else { return Path() }
        if smile < 0.01 { return Capsule().path(in: rect) }
        let curve = min(1, max(0, smile))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + h * (0.5 + 0.35 * curve)))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + h * (0.5 + 0.35 * curve)), control: CGPoint(x: rect.midX, y: rect.minY - h * 0.55 * curve))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY + h * (0.5 + 0.35 * curve)), control: CGPoint(x: rect.midX, y: rect.minY + h * (0.05 + 0.4 * (1 - curve))))
        path.closeSubpath()
        return path
    }
}

struct KelvinPresence: View {
    var expression: FormaExpression = .idle
    var animated = true
    // Audio magnitude is a future UI contract; current app never fabricates audio.
    var audioLevel: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0,
                                paused: !animated || reduceMotion || scenePhase != .active || expression == .offline)) { timeline in
            let t = animated && !reduceMotion && scenePhase == .active ? timeline.date.timeIntervalSinceReferenceDate : 0
            GeometryReader { geo in
                let unit = min(geo.size.width, geo.size.height) / 240
                let eye = expression.eyes
                let moving = animated && !reduceMotion && scenePhase == .active
                let phase = t.truncatingRemainder(dividingBy: 6.4)
                let blink: CGFloat = moving && expression != .sleep && expression != .offline && phase > 6.0 && phase < 6.22 ? max(0.08, CGFloat(abs(phase - 6.11) / 0.11)) : 1
                let breath = moving && expression != .offline ? CGFloat(sin(t * (expression == .sleep ? 0.7 : 1.5))) * 0.018 : 0
                let voice = moving ? min(1, max(0, audioLevel)) * 0.045 : 0
                let lookX: CGFloat = expression == .thinking ? 9 : expression == .searching && moving ? CGFloat(sin(t * 1.5)) * 10 : 0
                let lookY: CGFloat = expression == .thinking ? -9 : expression == .sleep ? 9 : 0
                let tilt = moving && expression == .thinking ? sin(t * 1.2) * 3 : expression == .curious ? -5 : expression == .confused ? 5 : 0
                ZStack {
                    FormaSilhouette().fill(Color.primary)
                    Group {
                        FormaEye(smile: expression == .success ? 1 : 0).frame(width: eye.0 * 1.33 * unit, height: max(2, eye.1 * 1.33 * blink) * unit)
                            .rotationEffect(.degrees(expression == .concerned ? -17 : 0))
                            .offset(x: (-35.5 + lookX) * unit, y: (-5 + lookY) * unit)
                        FormaEye(smile: expression == .success ? 1 : 0).frame(width: eye.2 * 1.33 * unit, height: max(2, eye.3 * 1.33 * blink) * unit)
                            .rotationEffect(.degrees(expression == .concerned ? 17 : 0))
                            .offset(x: (35.5 + lookX) * unit, y: (-5 + lookY) * unit)
                    }.foregroundStyle(Color(uiColor: .systemBackground))
                }
                .frame(width: 240 * unit, height: 240 * unit)
                .scaleEffect(x: 1 + breath + voice, y: 1 + breath - voice / 2)
                .rotationEffect(.degrees(tilt))
                .opacity(expression == .offline ? 0.35 : expression == .sleep ? 0.7 : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: expression)
        .accessibilityHidden(true) // State text is announced separately; no duplicate labels.
    }
}

#if DEBUG
struct FormaGallery_Previews: PreviewProvider {
    static var previews: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))]) {
                ForEach(FormaExpression.allCases, id: \.self) { expression in
                    VStack { KelvinPresence(expression: expression, animated: false).frame(width: 100); Text(expression.rawValue).font(.caption) }
                }
            }.padding()
        }.preferredColorScheme(.dark)
    }
}
#endif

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
