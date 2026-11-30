import SwiftUI
import Speech
import AVFoundation
import Combine

@MainActor final class VoiceInput: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published var transcript = ""
    @Published private(set) var recording = false
    @Published private(set) var speaking = false
    @Published private(set) var amplitude: Double = 0
    @Published var error: String?
    @Published var language = "ru-RU"
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var hasTap = false
    private var sessionID = UUID()
    private let speaker = AVSpeechSynthesizer()
    private var utteranceID: ObjectIdentifier?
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
                    if let result { self.transcript = result.bestTranscription.formattedString }
                    if failure != nil { self.stop(); self.error = "Recognition was interrupted. Review the recorded text." }
                    else if result?.isFinal == true { self.stop() }
                }
            }
        } catch { stop(); self.error = "Unable to start the microphone." }
    }
    func stop() {
        sessionID = UUID(); engine.stop(); if hasTap { engine.inputNode.removeTap(onBus:0); hasTap = false }
        request?.endAudio(); recognition?.cancel(); request = nil; recognition = nil; recording = false; amplitude = 0
        if !speaking { try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
    }
    func speak(_ text:String) {
        close(); guard !text.isEmpty else { return }; error = nil
        guard let voice = AVSpeechSynthesisVoice(language:language) else { error = "No speech voice is available for the selected language."; return }
        do { try AVAudioSession.sharedInstance().setCategory(.playback,mode:.spokenAudio); try AVAudioSession.sharedInstance().setActive(true) }
        catch { self.error = "Unable to configure playback."; return }
        let utterance = AVSpeechUtterance(string:text); utterance.voice = voice; utteranceID = ObjectIdentifier(utterance); speaking = true; speaker.speak(utterance)
    }
    func close() {
        utteranceID = nil; speaker.stopSpeaking(at:.immediate); speaking = false; stop()
    }
    private func finished(_ id:ObjectIdentifier) {
        guard utteranceID == id else { return }; utteranceID = nil; speaking = false
        if !recording { try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
    }
    nonisolated func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer, didFinish utterance:AVSpeechUtterance) { let id = ObjectIdentifier(utterance); Task { @MainActor [weak self] in self?.finished(id) } }
    nonisolated func speechSynthesizer(_ synthesizer:AVSpeechSynthesizer, didCancel utterance:AVSpeechUtterance) { let id = ObjectIdentifier(utterance); Task { @MainActor [weak self] in self?.finished(id) } }
}

/// Uses the same AppState conversation, model routing, and cancellation as text chat.
struct KelvinVoiceView: View {
    @ObservedObject var state: AppState
    let config: ModelConfig
    let routing: RoutingPolicy
    var basic = false
    @StateObject private var voice = VoiceInput()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var chat: UUID?
    @State private var autoSpeak = true
    @State private var sending = false
    @State private var confirm = false
    private var active: Bool { chat.map { state.runningIDs.contains($0) } ?? false }
    private var reply: Message? { state.conversations.first { $0.id == chat }?.messages.last }
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    KelvinPresence(expression: voice.recording ? .listening : voice.speaking ? .speaking : active ? .thinking : .idle).frame(width: 180)
                    Text(voice.recording ? "Listening" : voice.speaking ? "Speaking" : active ? "Thinking" : "Voice with Kelvin").font(.title2.weight(.medium))
                    Picker("Language", selection: $voice.language) { Text("Русский").tag("ru-RU"); Text("English").tag("en-US"); Text("O‘zbekcha").tag("uz-UZ") }.pickerStyle(.menu).disabled(voice.recording)
                    TextField("Review transcript", text: $voice.transcript, axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
                    if let error = voice.error { Text(error).font(.footnote).foregroundStyle(.secondary) }
                    if let chat, let stream = state.streamingText[chat], !stream.isEmpty { Text(stream).textSelection(.enabled) }
                    if let reply, reply.role == .assistant { Text(reply.text).textSelection(.enabled); Button("Read response") { voice.speak(reply.text) } }
                    Toggle("Speak completed responses", isOn: $autoSpeak)
                    HStack(spacing: 24) {
                        KelvinIconButton(symbol: voice.recording ? "stop.fill" : "mic", label: voice.recording ? "Stop listening" : "Start listening") { if voice.recording { voice.stop() } else { Task { await voice.start() } } }
                        KelvinIconButton(symbol: active ? "stop.fill" : "arrow.up", label: active ? "Stop request" : "Send transcript", prominent: true) { if active, let chat { state.stop(chat) } else { voice.close(); confirm = true } }.disabled(sending || (!active && voice.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                        KelvinIconButton(symbol: "speaker.slash", label: "Stop playback") { voice.close() }
                    }
                    Text("On-device speech recognition where supported. Review text before sending.").font(.footnote).foregroundStyle(.secondary)
                }.padding(24).frame(maxWidth: 540).frame(maxWidth: .infinity)
            }.navigationTitle("Voice").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { voice.close(); dismiss() } } }
        }
        .onAppear { chat = state.conversation }
        .onChange(of: active) { was, now in if was && !now && autoSpeak && phase == .active && !voice.recording, let chat, state.requestStatus[chat] == "Completed", let reply, reply.role == .assistant { voice.speak(reply.text) } }
        .onChange(of: phase) { _, value in if value != .active { voice.close() } }
        .onDisappear { voice.close() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in voice.close() }
        .confirmationDialog("Send this transcript?", isPresented: $confirm) {
            Button("Send") { let text = voice.transcript; sending = true; Task { defer { sending = false }; if chat == nil { await state.newChat(); chat = state.conversation }; guard let chat else { return }; state.conversation = chat; if state.send(text, config: config, policy: routing, basic: basic) { voice.transcript = "" } } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(basic ? "The transcript stays in this local chat." : "The permitted model receives the transcript and authorized conversation context.") }
    }
}
