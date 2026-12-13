#if os(iOS)
import SwiftUI
import Speech
import AVFoundation
import UIKit

/// In-memory speech capture. All observable state and lifecycle operations run on the main queue.
final class ComposerDictation: ObservableObject {
  @Published private(set) var active = false
  @Published private(set) var pending = false
  @Published private(set) var finishing = false
  @Published private(set) var draft = ComposerDictationDraft(original: "")
  @Published private(set) var elapsed: TimeInterval = 0
  @Published private(set) var levels = Array(repeating: Float(0), count: 40)
  private var generation = UUID()
  private var engine: AVAudioEngine?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var recognizer: SFSpeechRecognizer?
  private var tapped = false
  private var timer: DispatchWorkItem?
  private var deadline: DispatchWorkItem?
  private var previousSession: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions, Bool)?
  private var completion: ((String, Bool) -> Void)?
  private var errorHandler: ((String) -> Void)?
  private var sendRequested = false
  private var startedAt: TimeInterval?

  func start(original: String, locale: Locale, allowsNetwork: Bool,
             haptics: Bool, onFinish: @escaping (String, Bool) -> Void, onError: @escaping (String) -> Void) {
    guard !active, !pending, !finishing else { return }
    guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil,
          Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
      onError("Dictation permissions are not configured.")
      return
    }
    generation = UUID()
    let token = generation
    draft = .init(original: original)
    levels = Array(repeating: 0, count: 40)
    elapsed = 0; startedAt = nil
    pending = true
    completion = onFinish
    errorHandler = onError
    sendRequested = false
    SFSpeechRecognizer.requestAuthorization { [weak self] status in
      DispatchQueue.main.async {
        guard let self, self.generation == token else { return }
        guard status == .authorized else { self.fail("Speech recognition access denied."); return }
        AVAudioApplication.requestRecordPermission { [weak self] granted in
          DispatchQueue.main.async {
            guard let self, self.generation == token else { return }
            guard granted else { self.fail("Microphone access denied."); return }
            self.open(locale: locale, allowsNetwork: allowsNetwork, haptics: haptics, token: token)
          }
        }
      }
    }
  }
  private func open(locale: Locale, allowsNetwork: Bool, haptics: Bool, token: UUID) {
    guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
      fail("Speech recognition unavailable for this language."); return
    }
    guard recognizer.supportsOnDeviceRecognition || allowsNetwork else {
      fail("On-device dictation unavailable for this language. Choose another language."); return
    }
    do {
      let session = AVAudioSession.sharedInstance()
      previousSession = (session.category, session.mode, session.categoryOptions, session.allowHapticsAndSystemSoundsDuringRecording)
      try session.setCategory(.record, mode: .measurement, options: [])
      try session.setActive(true)
      try? session.setAllowHapticsAndSystemSoundsDuringRecording(haptics)
      let engine = AVAudioEngine()
      let input = engine.inputNode
      let format = input.outputFormat(forBus: 0)
      guard format.sampleRate > 0, format.channelCount > 0 else {
        fail("Microphone unavailable."); return
      }
      let request = SFSpeechAudioBufferRecognitionRequest()
      request.shouldReportPartialResults = true
      request.addsPunctuation = true
      request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
      self.engine = engine; self.request = request; self.recognizer = recognizer
      // The audio callback never changes SwiftUI state directly. Real PCM RMS, not a synthetic waveform.
      input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
        request.append(buffer)
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return }
        let count = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<count { sum += data[i] * data[i] }
        let db = 20 * log10(max(0.00001, sqrt(sum / Float(count))))
        let level = max(0, min(1, (db + 55) / 55))
        DispatchQueue.main.async { [weak self] in
          guard let self, self.generation == token, self.active, !self.finishing else { return }
          // Envelope smoothing keeps the real waveform responsive without jitter.
          let previous = self.levels.last ?? 0
          let smoothed = previous + (level - previous) * (level > previous ? 0.8 : 0.5)
          var next = self.levels; next.removeFirst(); next.append(smoothed)
          self.levels = next
          if let started = self.startedAt {
            let seconds = floor(ProcessInfo.processInfo.systemUptime - started)
            if seconds != self.elapsed { self.elapsed = seconds }
          }
        }
      }
      tapped = true
      task = recognizer.recognitionTask(with: request) { [weak self] result, error in
        let hypothesis = result?.bestTranscription.formattedString
        let final = result?.isFinal ?? false
        let message = error?.localizedDescription
        DispatchQueue.main.async { [weak self] in
          guard let self, self.generation == token else { return }
          if let hypothesis { self.draft.update(hypothesis) }
          if final { self.resolve(send: self.sendRequested) }
          else if let message {
            if self.finishing && self.draft.hasSpeech { self.resolve(send: self.sendRequested) }
            else { self.fail(message) }
          }
        }
      }
      engine.prepare(); try engine.start()
      startedAt = ProcessInfo.processInfo.systemUptime
      active = true; pending = false
      let limit = DispatchWorkItem { [weak self] in
        guard let self, self.generation == token else { return }; self.finish(send: false)
      }
      deadline = limit
      DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: limit)
    } catch { fail(error.localizedDescription) }
  }
  func finish(send: Bool) {
    guard active, !finishing else { return }
    sendRequested = send; finishing = true
    if let startedAt { elapsed = floor(ProcessInfo.processInfo.systemUptime - startedAt) }
    stopInput()
    request?.endAudio()
    request = nil
    let token = generation
    let fallback = DispatchWorkItem { [weak self] in
      guard let self, self.generation == token else { return }
      // Use latest real partial transcript if no final result arrives. Never invent missing words.
      self.resolve(send: self.sendRequested && self.draft.hasSpeech)
    }
    timer = fallback
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: fallback)
  }
  func interrupt() {
    guard active || pending else { return }
    // Preserve available words; never send automatically after an interruption.
    if active { resolve(send: false) } else { cancel() }
  }
  func cancel() { cleanup(); draft = .init(original: "") }
  private func resolve(send: Bool) {
    let value = draft.text
    let callback = completion
    let hasSpeech = draft.hasSpeech
    cleanup(); draft = .init(original: "")
    callback?(value, send && hasSpeech)
  }
  private func fail(_ message: String) {
    let report = errorHandler
    let callback = completion
    let value = draft.text
    let preserve = draft.hasSpeech
    cleanup(); draft = .init(original: "")
    if preserve { callback?(value, false) }
    report?(message)
  }
  private func stopInput() {
    engine?.stop()
    if tapped { engine?.inputNode.removeTap(onBus: 0); tapped = false }
  }
  private func cleanup() {
    generation = UUID()
    timer?.cancel(); timer = nil; deadline?.cancel(); deadline = nil
    stopInput(); request?.endAudio(); task?.cancel()
    task = nil; request = nil; engine = nil; recognizer = nil
    if let previousSession {
      let session = AVAudioSession.sharedInstance()
      try? session.setActive(false, options: .notifyOthersOnDeactivation)
      try? session.setCategory(previousSession.0, mode: previousSession.1, options: previousSession.2)
      try? session.setAllowHapticsAndSystemSoundsDuringRecording(previousSession.3)
      self.previousSession = nil
    }
    active = false; pending = false; finishing = false; sendRequested = false
    startedAt = nil; elapsed = 0; levels = Array(repeating: 0, count: 40)
    completion = nil; errorHandler = nil
  }
  deinit {
    timer?.cancel(); deadline?.cancel(); engine?.stop()
    if tapped { engine?.inputNode.removeTap(onBus: 0) }
    request?.endAudio(); task?.cancel()
    if let previousSession {
      let session = AVAudioSession.sharedInstance()
      try? session.setActive(false, options: .notifyOthersOnDeactivation)
      try? session.setCategory(previousSession.0, mode: previousSession.1, options: previousSession.2)
      try? session.setAllowHapticsAndSystemSoundsDuringRecording(previousSession.3)
    }
  }
}
#endif
