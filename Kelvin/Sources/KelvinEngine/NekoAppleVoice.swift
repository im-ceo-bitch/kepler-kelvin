#if canImport(AVFoundation) && (os(iOS) || os(macOS))
import AVFoundation
import Combine
import Foundation

/// The capture callback may fire as soon as AVAudioEngine starts. Keep it
/// closed until the greeting has been queued, so PCM cannot race ahead of it.
private final class NekoCaptureGate: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    func open() { lock.lock(); enabled = true; lock.unlock() }
    var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return enabled }
}

/// Native audio host. Explicit opt-in only. The provider may process
/// microphone content externally; this host never attaches Kelvin's Vault or memory.
@MainActor public final class NekoAppleVoice: ObservableObject {
    public enum Phase: String { case idle, connecting, listening, stopped, failed }
    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var presence = NekoPresence()
    @Published public private(set) var detail = ""
    private enum Outbound: Sendable { case pcm(Data), text(String), image(Data,String), playback(String,Bool), greeting, ping }
    private var connection: NekoLocalConnection?
    private var writer: Task<Void,Never>?, reader: Task<Void,Never>?, heartbeat: Task<Void,Never>?, timeout: Task<Void,Never>?
    private var out: AsyncStream<Outbound>.Continuation?
    private var engine: AVAudioEngine?, player: AVAudioPlayerNode?
    private var hasTap = false
    private var epoch = UUID(), playbackEpoch = UUID()
    private var speechID: String?, pendingFrames = 0
    private var imagePending = false
    private var lastVisual: ContinuousClock.Instant?
    private var drain: Task<Void,Never>?
    private let outputRate = 48_000.0
    private var audioSetupStep = "not started"
    private var headphonesWithoutAEC = false
    public init() {}
    public var sessionID: UUID { epoch }
    public var active: Bool { phase == .connecting || phase == .listening }

    public func start(relay: URL, token: String, language: String, acknowledged: Bool, localCertificateSHA256: String? = nil, headphonesWithoutAEC: Bool = false) async {
        guard !Task.isCancelled, !active, acknowledged, NekoWire.supportedLanguages.contains(language) else { return }
        #if os(macOS)
        self.headphonesWithoutAEC = headphonesWithoutAEC
        #else
        self.headphonesWithoutAEC = false
        #endif
        let id = UUID(); epoch = id; presence = NekoPresence(); detail = "Connecting…"; phase = .connecting
        let granted: Bool
        #if os(iOS)
        granted = await AVAudioApplication.requestRecordPermission()
        #else
        granted = await AVCaptureDevice.requestAccess(for: .audio)
        #endif
        guard epoch == id else { return }
        guard !Task.isCancelled else { stop(); return }
        guard granted else { fail("Microphone permission denied."); return }
        do {
            let c = try NekoLocalConnection(relay: relay,bearer:token,localCertificateSHA256:localCertificateSHA256); connection = c
            // Startup deadline also covers the WebSocket handshake and provider readiness.
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(25)); guard !Task.isCancelled, let self, self.epoch == id, self.phase == .connecting else { return }; self.fail("Live provider did not become ready.")
            }
            try await c.open(.audio,microphoneConsent:true,language:language)
            guard epoch == id, !Task.isCancelled else { await c.closeImmediately(); if epoch == id { stop() }; return }
            let stream = AsyncStream<Outbound>.makeStream(bufferingPolicy:.bufferingOldest(64)); out = stream.continuation
            writer = Task { [weak self] in
                do {
                    for await message in stream.stream {
                        try Task.checkCancellation()
                        switch message {
                        case .pcm(let data): try await c.sendMicrophone(data,rate:16_000)
                        case .text(let text): try await c.sendText(text)
                        case .image(let jpeg,let source):
                            try await c.sendImage(jpeg,source:source,consent:true)
                            if self?.epoch == id { self?.imagePending = false }
                        case .playback(let speech,let started): try await c.reportPlayback(speech,started:started)
                        case .greeting: try await c.greeting()
                        case .ping: try await c.ping()
                        }
                    }
                } catch { if !Task.isCancelled, self?.epoch == id { self?.fail("Live connection stopped while sending.") } }
            }
            reader = Task { [weak self] in
                do {
                    while !Task.isCancelled {
                        let event = try await c.nextEvent()
                        guard let self, self.epoch == id else { return }
                        if let event { try self.handle(event) }
                    }
                } catch { if !Task.isCancelled, self?.epoch == id { self?.fail("Live connection stopped.") } }
            }
            heartbeat = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for:.seconds(15)); guard !Task.isCancelled, let self, self.epoch == id else { return }; self.enqueue(.ping)
                }
            }
        } catch { if epoch == id { fail("Could not open the approved TLS relay.") } }
    }
    private func handle(_ event: NekoWire.Event) throws {
        presence.consume(event)
        switch event {
        case .ready(.audio):
            guard phase == .connecting else { return }
            print("LIVE AUDIO: relay/provider ready event received")
            do { try startAudio() } catch {
                let code = error as NSError
                let message = "Native audio setup failed at \(audioSetupStep) (\(code.domain), \(code.code))."
                print("LIVE AUDIO: \(message)")
                fail(message); return
            }
            phase = .listening; detail = headphonesWithoutAEC ? "Микрофон активен · наушники, без AEC" : "Live microphone active"; timeout?.cancel(); timeout = nil
        case .audio(let data,let id): try play(data,id:id)
        case .interrupted: cancelPlayback(report:true)
        case .unsupportedAudio: fail("Ogg audio is not supported by this native host.")
        case .ended: stop()
        case .failed: fail("Provider session failed.")
        case .status(let code):
            detail = code
            if code.hasPrefix("VOICE_INPUT_") || code == "CHARACTER_SWITCHING_TERMINAL" { fail("Microphone lease lost.") }
        default: break
        }
    }
    private func enqueue(_ message: Outbound) {
        guard let out else { return }
        if case .dropped = out.yield(message) { fail("Live send queue overloaded; session stopped.") }
    }
    public func sendText(_ text: String) { guard phase == .listening, !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, text.utf8.count <= 65536 else { return }; enqueue(.text(text)) }
    @discardableResult public func sendImage(_ jpeg: Data, source: String, confirmed: Bool) -> Bool {
        guard phase == .listening, confirmed, !imagePending, ["camera","screen","user_image"].contains(source), jpeg.count >= 4, jpeg.count <= 1_400_000, jpeg.starts(with:[255,216]), jpeg.suffix(2).elementsEqual([255,217]) else { return false }
        if source != "user_image" {
            let now = ContinuousClock.now
            if let lastVisual, lastVisual.duration(to:now) < .seconds(2) { return false }
            lastVisual=now
        }
        imagePending=true; enqueue(.image(jpeg,source)); return phase == .listening
    }
    public func stop() { terminate(); phase = .stopped; detail = "Microphone off" }
    private func fail(_ reason: String) { terminate(); phase = .failed; detail = reason }
    private func terminate() {
        epoch = UUID(); imagePending=false; lastVisual=nil; timeout?.cancel(); timeout = nil; heartbeat?.cancel(); heartbeat = nil
        reader?.cancel(); reader = nil; writer?.cancel(); writer = nil; out?.finish(); out = nil
        cancelPlayback(report:false)
        if hasTap { engine?.inputNode.removeTap(onBus:0); hasTap = false }
        engine?.stop(); engine = nil; player = nil
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation)
        #endif
        if let c = connection { Task { await c.closeImmediately() } }; connection = nil; presence = NekoPresence()
    }
    private func startAudio() throws {
        guard let out else { throw NekoWire.Failure.notReady }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance(); try session.setCategory(.playAndRecord,mode:.voiceChat,options:[.defaultToSpeaker,.allowBluetooth]); try session.setActive(true)
        #endif
        let e = AVAudioEngine(), p = AVAudioPlayerNode(); engine = e; player = p
        audioSetupStep = "I/O nodes"
        let input = e.inputNode
        #if os(macOS)
        // Instantiate both I/O nodes before changing the graph's voice processing mode.
        _ = e.outputNode
        #endif
        audioSetupStep = "voice processing"
        // Never silently bypass echo cancellation. A headphone-only diagnostic
        // mode must be explicitly selected in the engineering Mac UI.
        if !headphonesWithoutAEC { try input.setVoiceProcessingEnabled(true) }
        print("LIVE AUDIO: mode=\(headphonesWithoutAEC ? "headphones-no-AEC" : "system-AEC")")
        audioSetupStep = "hardware formats"
        let hardware = input.inputFormat(forBus:0)
        let source = input.outputFormat(forBus:0)
        let output = e.outputNode.outputFormat(forBus:0)
        print("LIVE AUDIO: input hardware=\(hardware.sampleRate)Hz/\(hardware.channelCount)ch capture=\(source.sampleRate)Hz/\(source.channelCount)ch output=\(output.sampleRate)Hz/\(output.channelCount)ch")
        guard hardware.sampleRate > 0, hardware.channelCount > 0, output.sampleRate > 0, output.channelCount > 0,
              source.sampleRate > 0, source.channelCount > 0,
              let target = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16_000,channels:1,interleaved:true),
              let converter = AVAudioConverter(from:source,to:target),
              let playback = AVAudioFormat(standardFormatWithSampleRate:outputRate,channels:1) else { throw NekoWire.Failure.invalidAudio }
        audioSetupStep = "player graph"
        e.attach(p); e.connect(p,to:e.mainMixerNode,format:playback)
        audioSetupStep = "microphone tap"
        let id = epoch
        let captureGate = NekoCaptureGate()
        input.installTap(onBus:0,bufferSize:960,format:source) { [weak self] buffer,_ in
            guard captureGate.isOpen else { return }
            let size = AVAudioFrameCount(ceil(Double(buffer.frameLength)*16_000/source.sampleRate))+64
            guard let converted = AVAudioPCMBuffer(pcmFormat:target,frameCapacity:size) else { return }
            var supplied = false; var error: NSError?
            let status = converter.convert(to:converted,error:&error) { _,flag in
                if supplied { flag.pointee = .noDataNow; return nil }; supplied = true; flag.pointee = .haveData; return buffer
            }
            guard status != .error, let samples = converted.int16ChannelData?[0], converted.frameLength > 0 else { return }
            let bytes = Data(bytes:samples,count:Int(converted.frameLength)*2)
            // Apple's Intel and ARM targets are little endian. Chunk to upstream's 120ms maximum.
            for index in stride(from:0,to:bytes.count,by:3840) {
                let chunk = bytes.subdata(in:index..<min(bytes.count,index+3840))
                if case .dropped = out.yield(.pcm(chunk)) {
                    Task { @MainActor [weak self] in if self?.epoch == id { self?.fail("Microphone queue overloaded.") } }; break
                }
            }
        }; hasTap = true
        audioSetupStep = "engine prepare"
        e.prepare()
        audioSetupStep = "engine start"
        try e.start()
        guard case .enqueued = out.yield(.greeting) else { throw NekoWire.Failure.notReady }
        captureGate.open()
        print("LIVE AUDIO: engine started")
    }
    private func play(_ data:Data,id:String) throws {
        guard phase == .listening, let p=player, !data.isEmpty, data.count.isMultiple(of:2),
              data.count/2 <= 96_000, let format=AVAudioFormat(standardFormatWithSampleRate:outputRate,channels:1),
              let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(data.count/2)),let dest=buffer.floatChannelData?[0] else { throw NekoWire.Failure.invalidAudio }
        if speechID != id { cancelPlayback(report:true); guard phase == .listening else { return }; speechID=id; enqueue(.playback(id,true)); guard phase == .listening else { return } }
        let frames=data.count/2
        guard pendingFrames+frames <= 96_000 else { throw NekoWire.Failure.invalidAudio }
        buffer.frameLength=AVAudioFrameCount(frames)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<frames { let lo=UInt16(raw[i*2]),hi=UInt16(raw[i*2+1]);dest[i]=Float(Int16(bitPattern:lo|(hi<<8)))/32768 }
        }
        pendingFrames+=frames; drain?.cancel(); drain=nil
        let generation=playbackEpoch
        p.scheduleBuffer(buffer,completionCallbackType:.dataPlayedBack) { [weak self] _ in Task { @MainActor in self?.played(frames,id:id,generation:generation) } }
        if !p.isPlaying { p.play() }
    }
    private func played(_ count:Int,id:String,generation:UUID) {
        guard generation == playbackEpoch, id == speechID else { return }; pendingFrames=max(0,pendingFrames-count)
        if pendingFrames == 0 {
            drain=Task { [weak self] in
                try? await Task.sleep(for:.milliseconds(150)); guard !Task.isCancelled, let self, self.playbackEpoch == generation, self.pendingFrames == 0, self.speechID == id else { return }
                self.speechID=nil; self.enqueue(.playback(id,false)); self.presence.playbackDrained()
            }
        }
    }
    private func cancelPlayback(report:Bool) {
        let old=speechID; playbackEpoch=UUID(); pendingFrames=0; speechID=nil; drain?.cancel(); drain=nil; player?.stop()
        if report, let old { enqueue(.playback(old,false)) }
    }
}
#endif
