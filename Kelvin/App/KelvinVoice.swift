import SwiftUI
import Speech
import AVFoundation
import Combine

@MainActor final class VoiceInput: NSObject, ObservableObject, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    @Published var transcript = ""
    @Published private(set) var recording = false
    @Published private(set) var speaking = false
    @Published private(set) var amplitude: Double = 0
    @Published var error: String?
    @Published var language = UserDefaults.standard.string(forKey: "kelvin.voice.language") ?? (Locale.current.language.languageCode?.identifier == "ru" ? "ru-RU" : "en-US")
    @Published private(set) var emotion: FormaExpression = .idle
    private var silence: Task<Void,Never>?
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var hasTap = false
    private var sessionID = UUID()
    private let speaker = AVSpeechSynthesizer()
    private var utteranceID: ObjectIdentifier?
    private var player: AVAudioPlayer?
    private var speechTask: Task<Void, Never>?
    private var meterTask: Task<Void, Never>?
    private var playbackID = UUID()
    @Published private(set) var preparingSpeech = false
    override init() { super.init(); speaker.delegate = self }

    func start() async {
        close(); let id = UUID(); sessionID = id; transcript = ""; error = nil
        let auth = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus,Never>) in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard sessionID == id else { return }
        let mic = await AVAudioApplication.requestRecordPermission()
        guard sessionID == id else { return }
        guard auth == .authorized, mic else { error = "Microphone or speech recognition permission was not granted."; return }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier:language)), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { error = "On-device recognition is unavailable for this language. You can type instead."; return }
        do {
            let audio = AVAudioSession.sharedInstance(); try audio.setCategory(.record,mode:.measurement); try audio.setActive(true)
            let r = SFSpeechAudioBufferRecognitionRequest(); r.requiresOnDeviceRecognition = true; r.shouldReportPartialResults = true; request = r
            let node = engine.inputNode, format = node.outputFormat(forBus:0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw KelvinError.invalidResponse }
            node.installTap(onBus:0,bufferSize:1024,format:format) { [weak self] buffer,_ in
                r.append(buffer)
                if let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                    let n = Int(buffer.frameLength); var energy: Float = 0
                    for i in 0..<n { energy += samples[i] * samples[i] }
                    let level = min(1, Double(sqrt(energy / Float(n))) * 4)
                    Task { @MainActor in guard let self, self.sessionID == id, self.recording else { return }; self.amplitude = 0.65 * self.amplitude + 0.35 * level }
                }
            }; hasTap = true; engine.prepare(); try engine.start(); recording = true
            recognition = recognizer.recognitionTask(with:r) { [weak self] result,failure in
                Task { @MainActor in
                    guard let self, self.sessionID == id else { return }
                    if let result {
                        let newText = result.bestTranscription.formattedString
                        if newText != self.transcript {
                            self.transcript = newText; self.silence?.cancel()
                            self.silence = Task { try? await Task.sleep(for: .seconds(1.8)); if !Task.isCancelled, self.sessionID == id, self.recording { self.stop() } }
                        }
                    }
                    if failure != nil { self.error = "Recognition was interrupted. Review the recorded text."; self.stop() }
                    else if result?.isFinal == true { self.stop() }
                }
            }
        } catch { stop(); self.error = "Unable to start the microphone." }
    }
    func stop() {
        silence?.cancel(); silence = nil; sessionID = UUID(); engine.stop(); if hasTap { engine.inputNode.removeTap(onBus:0); hasTap = false }
        request?.endAudio(); recognition?.cancel(); request = nil; recognition = nil; recording = false; amplitude = 0
        if !speaking { try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
    }
    func speak(_ text:String, tone: KelvinTone? = nil, expressive: (@MainActor () async throws -> Data)? = nil) {
        close(); guard !text.isEmpty else { return }; error = nil
        guard let expressive else { speakNative(text, tone: tone); return }
        let id = UUID(); playbackID = id; preparingSpeech = true; speaking = true
        emotion = tone.map(KelvinProsody.expression) ?? KelvinProsody.expression(text, humor: 0.55)
        speechTask = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await expressive(); try Task.checkCancellation(); guard playbackID == id else { return }
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio); try AVAudioSession.sharedInstance().setActive(true)
                let audio = try AVAudioPlayer(data: data); audio.delegate = self; audio.isMeteringEnabled = true; player = audio
                guard audio.play() else { throw KelvinError.invalidResponse }; preparingSpeech = false
                meterTask = Task { [weak self] in
                    while !Task.isCancelled, let self, self.playbackID == id, let audio = self.player, audio.isPlaying {
                        audio.updateMeters(); self.amplitude = min(1, max(0, pow(10, Double(audio.averagePower(forChannel: 0)) / 20) * 3))
                        try? await Task.sleep(for: .milliseconds(33))
                    }
                }
            } catch {
                guard playbackID == id, !Task.isCancelled else { return }; player?.stop(); player = nil; preparingSpeech = false; speakNative(text, tone: tone)
            }
        }
    }
    private func speakNative(_ text: String, tone: KelvinTone?) {
        error = nil
        guard let voice = AVSpeechSynthesisVoice(language:language) else { error = "No speech voice is available for the selected language."; speaking = false; return }
        do { try AVAudioSession.sharedInstance().setCategory(.playback,mode:.spokenAudio); try AVAudioSession.sharedInstance().setActive(true) }
        catch { self.error = "Unable to configure playback."; speaking = false; return }
        let utterance = AVSpeechUtterance(string:text); utterance.voice = voice
        let defaults = UserDefaults.standard
        let energy = defaults.object(forKey: "kelvin.voice.energy") as? Double ?? 0.45
        let warmth = defaults.object(forKey: "kelvin.voice.warmth") as? Double ?? 0.75
        let humor = defaults.object(forKey: "kelvin.voice.humor") as? Double ?? 0.55
        emotion = tone.map(KelvinProsody.expression) ?? KelvinProsody.expression(text, humor: humor)
        let lively = emotion == .success || emotion == .excited
        utterance.rate = Float(0.43 + energy * 0.10 + (lively ? 0.025 : 0))
        utterance.pitchMultiplier = Float(0.85 + warmth * 0.18 + (lively ? 0.09 : emotion == .concerned ? -0.06 : 0))
        utterance.preUtteranceDelay = 0.12; utterance.postUtteranceDelay = 0.16
        utteranceID = ObjectIdentifier(utterance); speaking = true; speaker.speak(utterance)
    }
    func close() {
        playbackID = UUID(); speechTask?.cancel(); speechTask = nil; meterTask?.cancel(); meterTask = nil; player?.stop(); player = nil; preparingSpeech = false
        utteranceID = nil; speaker.stopSpeaking(at:.immediate); speaking = false; stop()
    }
    private func finished(_ id:ObjectIdentifier) {
        guard utteranceID == id else { return }; utteranceID = nil; speaking = false
        if !recording { try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
    }
    private func playerFinished(_ id: ObjectIdentifier) {
        guard let player, ObjectIdentifier(player) == id else { return }; self.player = nil; meterTask?.cancel(); meterTask = nil; amplitude = 0; speaking = false; preparingSpeech = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) { let id = ObjectIdentifier(player); Task { @MainActor [weak self] in self?.playerFinished(id) } }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) { let id = ObjectIdentifier(player); Task { @MainActor [weak self] in self?.playerFinished(id) } }
    nonisolated func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer, didFinish utterance:AVSpeechUtterance) { let id = ObjectIdentifier(utterance); Task { @MainActor [weak self] in self?.finished(id) } }
    nonisolated func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer, didCancel utterance:AVSpeechUtterance) { let id = ObjectIdentifier(utterance); Task { @MainActor [weak self] in self?.finished(id) } }
}

// Rule-based prosody; native TTS is not a neural emotional voice.
enum KelvinProsody {
    static func expression(_ tone: KelvinTone) -> FormaExpression {
        switch tone { case .calm: return .speaking; case .happy: return .excited; case .amused: return .success; case .surprised: return .curious; case .caring: return .concerned; case .serious: return .confirmation; case .thoughtful: return .thinking; case .confident: return .understanding }
    }
    static func expression(_ text: String, humor: Double) -> FormaExpression {
        let t = text.lowercased()
        if ["сожалею", "понимаю", "sorry", "understand how"].contains(where: { t.contains($0) }) { return .concerned }
        if humor > 0.25 && ["ха-ха", "haha", "шутка", "funny"].contains(where: { t.contains($0) }) { return .success }
        if ["отлично", "great news", "замечательно", "wonderful"].contains(where: { t.contains($0) }) { return .excited }
        if t.contains("?") { return .curious }
        return .speaking
    }
}

/// The first launch uses local intelligence. External transcripts always require a separate send action.
@MainActor struct KelvinVoiceView: View {
    @ObservedObject var state: AppState
    let config: ModelConfig
    let routing: RoutingPolicy
    var basic = false
    var firstMeeting = false
    @StateObject private var voice = VoiceInput()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var chat: UUID?
    @State private var sending = false
    @State private var muted = false
    @State private var continuous = false
    @State private var showText = false
    @State private var captions = true
    @State private var greeting = ""
    @State private var started = false
    @State private var confirm = false
    @State private var autoSubmit = false
    @State private var allowExpressive = false
    @State private var explainExpressive = false
    @State private var startingMicrophone = false
    @State private var vaultIntent: VaultIntent?
    @AppStorage("kelvin.understanding.learningEnabled") private var learningEnabled = false
    private var local: Bool { basic || state.conversations.first(where: { $0.id == chat })?.localOnly == true }
    private var active: Bool { chat.map { state.runningIDs.contains($0) } ?? false }
    private var reply: Message? { state.conversations.first { $0.id == chat }?.messages.last }
    private var expression: FormaExpression { voice.recording ? .listening : voice.speaking ? voice.emotion : active ? .thinking : .idle }
    private var status: String { voice.preparingSpeech ? "Preparing voice" : voice.recording ? "Listening" : voice.speaking ? "Speaking" : active ? "Thinking" : muted ? "Microphone off" : "I’m here" }
    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: 18) {
                        Spacer(minLength: 12)
                        KelvinPresence(expression: expression, audioLevel: CGFloat(voice.amplitude)).frame(width: min(240, geometry.size.width * 0.64))
                            .animation(.easeInOut(duration: 0.24), value: expression)
                        HStack(spacing: 7) { Circle().fill(voice.recording || voice.speaking ? KelvinDesign.signal : Color.secondary).frame(width: 7, height: 7); Text(LocalizedStringKey(status)).font(.subheadline).foregroundStyle(.secondary) }
                        if captions { Text(voice.recording && !voice.transcript.isEmpty ? voice.transcript : (reply?.role == .assistant ? reply?.text ?? greeting : greeting)).font(.body).multilineTextAlignment(.center).frame(maxWidth: 420).textSelection(.enabled) }
                        if let error = voice.error { Text(error).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                        Spacer(minLength: 12)
                        if showText || (!local && !voice.transcript.isEmpty && !voice.recording) {
                            TextField("Write to Kelvin…", text: $voice.transcript, axis: .vertical).lineLimit(1...4).padding(14).background(KelvinDesign.surface, in: RoundedRectangle(cornerRadius: 18))
                            KelvinPrimaryButton(title: local ? "Send" : "Review and send") { if local || VaultIntent.detect(voice.transcript) != nil { submit() } else { confirm = true } }.disabled(sending || active || voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        if local && !state.hasConversationalBasic && !voice.recording && !voice.speaking && !active {
                            VStack(spacing: 8) {
                                if let progress = state.basicDownloadProgress { ProgressView(value: progress); Button("Cancel download") { state.cancelBasicDownload() }.kelvinGlass() }
                                else { Button("Enable private conversational intelligence · 639 MB") { state.downloadBasic() }.font(.footnote).kelvinGlass() }
                                if !state.basicDownloadStatus.isEmpty { Text(state.basicDownloadStatus).font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                        if firstMeeting && !continuous && !muted && !voice.recording && !voice.speaking && !active && !showText && (reply == nil) {
                            KelvinPrimaryButton(title: "Let’s talk") { beginListening() }
                            Text("Microphone and speech recognition are requested only when you choose to talk.").font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        HStack(spacing: 24) {
                            KelvinIconButton(symbol: "keyboard", label: "Type instead") { continuous = false; autoSubmit = false; voice.close(); showText.toggle() }
                            KelvinIconButton(symbol: voice.recording ? "mic.slash" : voice.speaking ? "waveform" : "mic", label: voice.recording ? "Mute microphone" : "Talk or interrupt", prominent: true) {
                                if voice.recording { continuous = false; autoSubmit = false; muted = true; voice.stop(); showText = !voice.transcript.isEmpty }
                                else { muted = false; beginListening() }
                            }.disabled(active || sending || startingMicrophone)
                            KelvinIconButton(symbol: "xmark", label: "End conversation") { continuous = false; autoSubmit = false; voice.close(); dismiss() }
                        }
                        if active { Button("Stop request") { if let chat { state.stop(chat) }; continuous = false }.kelvinGlass() }
                        Text(LocalizedStringKey(local ? (state.hasConversationalBasic ? "Private conversational intelligence" : "Kelvin Basic · local tools") : "Connected model · Review before sending")).font(.caption2).foregroundStyle(.secondary)
                    }.padding(24).frame(minHeight: max(0, geometry.size.height - 12)).frame(maxWidth: .infinity)
                }.scrollDismissesKeyboard(.interactively)
            }.navigationBarTitleDisplayMode(.inline).toolbar {
                ToolbarItem(placement: .principal) { KelvinWordmark(width: 84) }
                ToolbarItem(placement: .topBarLeading) { Menu { ForEach(["ru-RU", "en-US", "uz-UZ", "tr-TR"], id: \.self) { code in Button(code) { continuous = false; autoSubmit = false; voice.close(); voice.language = code; UserDefaults.standard.set(code, forKey: "kelvin.voice.language") } } } label: { Image(systemName: "globe") }.accessibilityLabel("Voice language") }
                ToolbarItem(placement: .topBarTrailing) { Menu { Toggle("Show captions", isOn: $captions); Toggle("Learn from my messages", isOn: $learningEnabled); if !local && state.expressiveVoiceID != nil { Button(LocalizedStringKey(allowExpressive ? "Turn off expressive cloud voice" : "Enable expressive voice for this conversation")) { if allowExpressive { allowExpressive = false; voice.close() } else { explainExpressive = true } } } } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("Voice preferences") }
            }
        }
        .task {
            guard !started else { return }; started = true; chat = state.conversation
            if firstMeeting {
                greeting = voice.language == "ru-RU" ? "Привет! Я Келвин. Рад познакомиться. Можем поговорить? Расскажи немного о себе или просто скажи, чем помочь." : voice.language == "uz-UZ" ? "Salom! Men Kelvin. Tanishganimdan xursandman. Sizga qanday yordam beray?" : voice.language == "tr-TR" ? "Merhaba! Ben Kelvin. Tanıştığımıza memnun oldum. Sana nasıl yardımcı olabilirim?" : "Hello! I’m Kelvin. Nice to meet you. Tell me a little about yourself, or just tell me what you need."
                voice.speak(greeting)
            } else { greeting = voice.language == "ru-RU" ? "Я рядом. Чем займёмся?" : "I’m here. What shall we do?" }
        }
        .onChange(of: voice.recording) { was, now in
            if was && !now && autoSubmit && local && phase == .active && voice.error == nil && !voice.transcript.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { autoSubmit = false; submit() }
            else if was && !now && !voice.transcript.isEmpty { showText = true }
        }
        .onChange(of: active) { was, now in
            if was && !now && phase == .active, let chat, state.requestStatus[chat] == "Completed", let reply, reply.role == .assistant { if allowExpressive && !local && state.expressiveVoiceID != nil { voice.speak(reply.text, tone: reply.voiceTone, expressive: { try await state.expressiveAudio(for: reply, conversation: chat, authorized: allowExpressive && !local) }) } else { voice.speak(reply.text, tone: reply.voiceTone) } }
            else if was && !now { continuous = false }
        }
        .onChange(of: voice.speaking) { was, now in
            if was && !now && continuous && !muted && phase == .active && !active && !sending { beginListening() }
        }
        .onChange(of: phase) { _, value in if value == .background { continuous = false; autoSubmit = false; voice.close() } }
        .onDisappear { continuous = false; autoSubmit = false; voice.close() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in continuous = false; autoSubmit = false; voice.close() }
        .confirmationDialog("Use expressive cloud voice?", isPresented: $explainExpressive, titleVisibility: .visible) { Button("Allow for this conversation") { allowExpressive = true }; Button("Cancel", role: .cancel) {} } message: { Text("Only Kelvin’s spoken answers will be sent to ElevenLabs, which may charge your account. No microphone audio or Vault items are sent. Do not enable this for sensitive conversations. Local-only conversations always use native speech.") }
        .sheet(item: $vaultIntent) { intent in if let w = state.workspace { VaultIntentSheet(state: state, workspace: w, intent: intent) } }
        .confirmationDialog("Send this transcript?", isPresented: $confirm) { Button("Send") { submit() }; Button("Cancel", role: .cancel) {} } message: { Text("Your connected model receives this transcript and authorized conversation context.") }
    }
    private func beginListening() {
        guard !sending && !active && !startingMicrophone && !voice.recording else { return }; startingMicrophone = true; continuous = false; autoSubmit = false; voice.close(); showText = false; muted = false; continuous = local; autoSubmit = local
        Task { await voice.start(); startingMicrophone = false; if voice.error != nil { continuous = false; autoSubmit = false; showText = true } }
    }
    private func submit() {
        let text = LearningCommand.recognizes(voice.transcript) ? voice.transcript : voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !active, !sending else { return }
        if let intent = VaultIntent.detect(text) { continuous = false; autoSubmit = false; voice.close(); voice.transcript = ""; showText = false; vaultIntent = intent; return }
        autoSubmit = false; voice.close(); sending = true
        Task { defer { sending = false }; if chat == nil { await state.newChat(); chat = state.conversation }; guard let chat else { return }; state.conversation = chat; if state.send(text, config: config, policy: routing, basic: local, voice: true) { voice.transcript = ""; showText = false } else { continuous = false; showText = true } }
    }
}
