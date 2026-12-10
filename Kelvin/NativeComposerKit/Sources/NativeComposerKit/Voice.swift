#if os(iOS)
  import SwiftUI
  import AVFoundation
  import UIKit

  /// Optional local recorder. No network or transcription. Finished file belongs to the recipient.
  final class ComposerRecorder: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published private(set) var active = false
    @Published private(set) var pending = false
    @Published private(set) var stopped = false
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: 40)
    @Published private(set) var elapsed: TimeInterval = 0
    private var recorder: AVAudioRecorder?
    private var url: URL?
    private var timer: Timer?
    private var generation = UUID()
    private var ownsSession = false
    private var priorCategory: AVAudioSession.Category = .soloAmbient
    private var priorMode: AVAudioSession.Mode = .default
    private var priorOptions: AVAudioSession.CategoryOptions = []
    var onError: (String) -> Void = { _ in }
    func start() {
      guard !active && !pending else { return }
      guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
        onError("Missing NSMicrophoneUsageDescription")
        return
      }
      pending = true
      let token = UUID()
      generation = token
      AVAudioApplication.requestRecordPermission { [weak self] granted in
        DispatchQueue.main.async {
          guard let self, self.generation == token else { return }
          self.pending = false
          guard granted else {
            self.onError("Microphone access denied")
            return
          }
          do {
            let session = AVAudioSession.sharedInstance()
            self.priorCategory = session.category
            self.priorMode = session.mode
            self.priorOptions = session.categoryOptions
            self.ownsSession = true
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(
              UUID().uuidString
            ).appendingPathExtension("m4a")
            self.url = url
            let recorder = try AVAudioRecorder(
              url: url,
              settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
              ])
            self.recorder = recorder
            recorder.delegate = self
            recorder.isMeteringEnabled = true
            guard recorder.record() else {
              throw NSError(
                domain: "NativeComposerKit", code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Audio recorder did not start"])
            }
            self.levels = Array(repeating: 0, count: 40)
            self.elapsed = 0
            self.stopped = false
            self.active = true
            self.timer = Timer.scheduledTimer(withTimeInterval: 0.06, repeats: true) {
              [weak self] _ in self?.tick()
            }
          } catch {
            self.cancel()
            self.onError(error.localizedDescription)
          }
        }
      }
    }
    private func tick() {
      guard let recorder else { return }
      if !recorder.isRecording {
        cancel()
        onError("Recording interrupted")
        return
      }
      recorder.updateMeters()
      elapsed = recorder.currentTime
      let level = max(0, min(1, (recorder.averagePower(forChannel: 0) + 55) / 55))
      levels.removeFirst()
      levels.append(level)
      if elapsed >= 300 { stopCapture() }
    }
    func stopCapture() {
      guard active, !stopped else { return }
      timer?.invalidate()
      timer = nil
      recorder?.delegate = nil
      recorder?.stop()
      recorder = nil
      stopped = true
      releaseSession()
    }
    private func releaseSession() {
      if ownsSession {
        let session = AVAudioSession.sharedInstance()
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
        try? session.setCategory(priorCategory, mode: priorMode, options: priorOptions)
        ownsSession = false
      }
    }
    func finish() -> URL? {
      guard active, let url else { return nil }
      stop()
      self.url = nil
      return url
    }
    func cancel() {
      stop()
      if let url { try? FileManager.default.removeItem(at: url) }
      url = nil
    }
    private func stop() {
      generation = UUID()
      pending = false
      timer?.invalidate()
      timer = nil
      recorder?.delegate = nil
      recorder?.stop()
      recorder = nil
      active = false
      stopped = false
      releaseSession()
    }
    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
      cancel()
      onError(error?.localizedDescription ?? "Recording error")
    }
    deinit {
      timer?.invalidate()
      recorder?.stop()
      if let url { try? FileManager.default.removeItem(at: url) }
      if ownsSession {
        let s = AVAudioSession.sharedInstance()
        try? s.setActive(false, options: .notifyOthersOnDeactivation)
        try? s.setCategory(priorCategory, mode: priorMode, options: priorOptions)
      }
    }
  }
  struct ComposerWave: View {
    let levels: [Float]
    var body: some View {
      Canvas { context, size in
        let spacing = size.width / CGFloat(max(1, levels.count))
        for (i, level) in levels.enumerated() {
          let h = max(3, CGFloat(level) * size.height)
          let rect = CGRect(
            x: CGFloat(i) * spacing, y: (size.height - h) / 2, width: max(1, spacing * 0.4),
            height: h)
          context.fill(Path(roundedRect: rect, cornerRadius: 1.2), with: .foreground)
        }
      }.frame(height: 27).accessibilityHidden(true)
    }
  }
  struct ComposerCamera: UIViewControllerRepresentable {
    var completion: (Data?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
      let p = UIImagePickerController()
      p.sourceType = .camera
      p.delegate = context.coordinator
      p.cameraCaptureMode = .photo
      return p
    }
    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}
    final class Coordinator: NSObject, UIImagePickerControllerDelegate,
      UINavigationControllerDelegate
    {
      let parent: ComposerCamera
      init(_ parent: ComposerCamera) { self.parent = parent }
      func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        parent.completion(nil)
      }
      func imagePickerController(
        _ picker: UIImagePickerController,
        didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
      ) { parent.completion((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.9)) }
    }
  }
#endif
