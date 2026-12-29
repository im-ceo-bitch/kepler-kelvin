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
        onError("Microphone permission is not configured.")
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
            self.onError("Microphone access denied.")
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
      let message = error?.localizedDescription ?? "Recording error"
      DispatchQueue.main.async { [weak self, weak recorder] in
        guard let self, let recorder, self.recorder === recorder else { return }
        self.cancel(); self.onError(message)
      }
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
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
      if reduced {
        Image(systemName: "waveform").font(.title3)
          .frame(maxWidth: .infinity, minHeight: 27)
          .accessibilityHidden(true)
      } else { waveform }
    }
    private var waveform: some View {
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
  // Opt-in compact camera sheet; the previous system camera remains available to other hosts.
  private final class ComposerCaptureSession: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "NativeComposerKit.camera", qos: .userInitiated)
    private let output = AVCapturePhotoOutput()
    private var input: AVCaptureDeviceInput?
    // Only the serial capture queue reads/writes the capture request.
    private var completion: (settingsID: Int64, token: UUID, callback: (Data?) -> Void)?
    @Published private(set) var ready = false
    @Published private(set) var failed = false
    @Published private(set) var capturing = false
    // Presentation state is main-queue confined; callbacks carry their generation.
    private var visible = false
    private var generation = UUID()
    func start() {
      let token = UUID(); generation = token
      visible = true; failed = false; ready = false; capturing = false
      guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { failed = true; return }
      queue.async { [self] in
        if input == nil {
          session.beginConfiguration(); session.sessionPreset = .photo
          guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                let camera = try? AVCaptureDeviceInput(device: device), session.canAddInput(camera), session.canAddOutput(output) else {
            session.commitConfiguration()
            DispatchQueue.main.async { if self.generation == token && self.visible { self.failed = true } }
            return
          }
          session.addInput(camera); input = camera; session.addOutput(output); session.commitConfiguration()
        }
        if !session.isRunning { session.startRunning() }
        let running = session.isRunning
        DispatchQueue.main.async {
          guard self.generation == token, self.visible else { return }
          self.ready = running; self.failed = !running
        }
      }
    }
    func stop() {
      generation = UUID(); visible = false; ready = false; capturing = false
      queue.async { [self] in completion = nil; if session.isRunning { session.stopRunning() } }
    }
    func flip() {
      guard visible, ready, !capturing else { return }
      let token = generation; ready = false
      queue.async { [self] in
        guard let old = input else {
          DispatchQueue.main.async { if self.generation == token && self.visible { self.failed = true } }; return
        }
        let position: AVCaptureDevice.Position = old.device.position == .back ? .front : .back
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position), let replacement = try? AVCaptureDeviceInput(device: device) else {
          DispatchQueue.main.async { if self.generation == token && self.visible { self.ready = true } }; return
        }
        session.beginConfiguration(); session.removeInput(old)
        if session.canAddInput(replacement) { session.addInput(replacement); input = replacement }
        else if session.canAddInput(old) { session.addInput(old) } else { input = nil }
        session.commitConfiguration()
        let usable = input != nil && session.isRunning
        DispatchQueue.main.async {
          guard self.generation == token, self.visible else { return }
          self.ready = usable; self.failed = !usable
        }
      }
    }
    func take(_ result: @escaping (Data?) -> Void) {
      guard visible, ready, !capturing else { return }
      let token = generation; capturing = true
      queue.async { [self] in
        guard session.isRunning, let connection = output.connection(with: .video), connection.isEnabled, connection.isActive,
              completion == nil else {
          DispatchQueue.main.async {
            if self.generation == token && self.visible { self.capturing = false; self.failed = true }
          }
          return
        }
        let settings = output.availablePhotoCodecTypes.contains(.jpeg) ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg]) : AVCapturePhotoSettings()
        completion = (settings.uniqueID, token, result)
        if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
        output.capturePhoto(with: settings, delegate: self)
      }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
      let id = photo.resolvedSettings.uniqueID
      let raw = error == nil ? photo.fileDataRepresentation() : nil
      let jpeg = raw.flatMap { data -> Data? in
        guard data.count <= 50 * 1024 * 1024 else { return nil }
        if data.starts(with: [255,216,255]) { return data }
        return UIImage(data: data)?.jpegData(compressionQuality: 0.9)
      }
      finishCapture(id, bytes: jpeg)
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
      // Terminal failure can arrive without a processing callback.
      if error != nil { finishCapture(resolvedSettings.uniqueID, bytes: nil) }
    }
    private func finishCapture(_ id: Int64, bytes: Data?) {
      queue.async { [self] in
        guard let request = completion, request.settingsID == id else { return }
        completion = nil
        DispatchQueue.main.async {
          guard self.visible, self.generation == request.token else { return }
          self.capturing = false
          if let bytes { request.callback(bytes) } else { self.failed = true }
        }
      }
    }
  }
  private final class ComposerCameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
  }
  private struct ComposerCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> ComposerCameraPreviewView {
      let view = ComposerCameraPreviewView(); view.previewLayer.session = session; view.previewLayer.videoGravity = .resizeAspectFill
      if let connection = view.previewLayer.connection, connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
      return view
    }
    func updateUIView(_ uiView: ComposerCameraPreviewView, context: Context) {
      if let connection = uiView.previewLayer.connection, connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
    }
  }
  struct ComposerCompactCamera: View {
    let completion: (Data?) -> Void
    @StateObject private var capture = ComposerCaptureSession()
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceTransparency) private var reduced
    var body: some View {
      ZStack(alignment: .bottom) {
        Color.black.ignoresSafeArea()
        ComposerCameraPreview(session: capture.session).ignoresSafeArea()
        if capture.failed {
          Text("Camera unavailable").foregroundStyle(.white).padding().background(.black.opacity(reduced ? 1 : 0.65), in: Capsule()).frame(maxHeight: .infinity)
        } else if !capture.ready {
          ProgressView().tint(.white).frame(maxHeight: .infinity)
        }
        HStack {
          Button { capture.stop(); completion(nil) } label: { Image(systemName: "chevron.left").font(.system(size: 20, weight: .semibold)).frame(width: 48, height: 48).background(.black.opacity(reduced ? 1 : 0.55), in: Circle()) }
            .accessibilityLabel("Close camera")
          Spacer()
          Button { capture.take(completion) } label: {
            ZStack { Circle().strokeBorder(.white, lineWidth: 3).frame(width: 66, height: 66); Circle().fill(.white).frame(width: 54, height: 54) }
          }.accessibilityLabel("Take photo").disabled(!capture.ready || capture.capturing)
          Spacer()
          Button { capture.flip() } label: { Image(systemName: "camera.rotate").font(.system(size: 20, weight: .medium)).frame(width: 48, height: 48).background(.black.opacity(reduced ? 1 : 0.55), in: Circle()) }
            .accessibilityLabel("Switch camera").disabled(!capture.ready || capture.capturing)
        }.buttonStyle(KelvinPressStyle()).foregroundStyle(.white).padding(.horizontal, 24).padding(.bottom, 16)
      }.onAppear { capture.start() }.onDisappear { capture.stop() }
        .onChange(of: phase) { _, next in if next == .background { capture.stop(); completion(nil) } }
    }
  }
#endif
