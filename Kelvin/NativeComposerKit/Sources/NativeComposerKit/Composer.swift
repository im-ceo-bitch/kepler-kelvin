#if os(iOS)
  import SwiftUI
  import UIKit
  import PhotosUI
  import UniformTypeIdentifiers
  import AVFoundation
  import CoreTransferable

  public struct NativeComposer: View {
    @Binding var text: String
    @Binding var attachments: [ComposerAttachment]
    @Binding var model: Int
    @Binding var focused: Bool
    var models: [String]
    var onSend: (ComposerSubmission) -> Void
    var onVoice: () -> Void
    var onPlugins: () -> Void
    var onCamera: () -> Void
    var configuration: ComposerConfiguration
    var isGenerating: Bool
    var onStop: () -> Void
    var onVoiceRecording: (URL) -> Void
    var canSubmit: (ComposerSubmission) -> Bool
    @Environment(\.composerPortal) private var portal
    @StateObject private var localPortal = ComposerPresentation()
    public init(
      text: Binding<String>, attachments: Binding<[ComposerAttachment]>, model: Binding<Int>,
      focused: Binding<Bool>, models: [String] = ["Instant", "Средний", "Высокий"],
      configuration: ComposerConfiguration = .init(), isGenerating: Bool = false,
      onSend: @escaping (ComposerSubmission) -> Void, onVoice: @escaping () -> Void = {},
      onPlugins: @escaping () -> Void = {}, onCamera: @escaping () -> Void = {},
      onStop: @escaping () -> Void = {},
      onVoiceRecording: @escaping (URL) -> Void = { try? FileManager.default.removeItem(at: $0) },
      canSubmit: @escaping (ComposerSubmission) -> Bool = { _ in true }
    ) {
      _text = text
      _attachments = attachments
      _model = model
      _focused = focused
      self.models = models
      self.configuration = configuration
      self.isGenerating = isGenerating
      self.onSend = onSend
      self.onVoice = onVoice
      self.onPlugins = onPlugins
      self.onCamera = onCamera
      self.onStop = onStop
      self.onVoiceRecording = onVoiceRecording
      self.canSubmit = canSubmit
    }
    public var body: some View {
      ComposerSurface(
        text: $text, attachments: $attachments, model: $model, focused: $focused, models: models,
        configuration: configuration, isGenerating: isGenerating, portal: portal ?? localPortal,
        hosted: portal != nil, onSend: onSend, onVoice: onVoice, onPlugins: onPlugins,
        onCamera: onCamera, onStop: onStop, onVoiceRecording: onVoiceRecording, canSubmit: canSubmit
      )
    }
  }
  private struct ComposerSurface: View {
    @Binding var text: String
    @Binding var attachments: [ComposerAttachment]
    @Binding var model: Int
    @Binding var focused: Bool
    let models: [String]
    let configuration: ComposerConfiguration
    let isGenerating: Bool
    @ObservedObject var portal: ComposerPresentation
    let hosted: Bool
    let onSend: (ComposerSubmission) -> Void
    let onVoice: () -> Void
    let onPlugins: () -> Void
    let onCamera: () -> Void
    let onStop: () -> Void
    let onVoiceRecording: (URL) -> Void
    let canSubmit: (ComposerSubmission) -> Bool
    @StateObject private var recorder = ComposerRecorder()
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.accessibilityReduceTransparency) private var reducedTransparency
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var photos: [PhotosPickerItem] = []
    @State private var photoPicker = false
    @State private var filePicker = false
    @State private var cameraPicker = false
    @State private var importing = false
    @State private var importTask: Task<Void, Never>?
    @State private var textHeight: CGFloat = 32
    @State private var error: String?
    @State private var focusBeforeVoice = false
    @State private var restorePickerFocus = false
    @State private var availableWidth: CGFloat = 375
    private var ready: Bool {
      !configuration.inputLocked && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty)
    }
    private var expanded: Bool { focused || !attachments.isEmpty || !text.isEmpty }
    private var motion: Animation {
      reducedMotion
        ? .easeOut(duration: 0.12)
        : .spring(
          response: max(0.1, configuration.response),
          dampingFraction: min(1, max(0.1, configuration.damping)))
    }
    private var surface: Color {
      scheme == .dark ? configuration.darkSurface : configuration.lightSurface
    }
    private var currentModel: Int { min(max(0, model), max(0, models.count - 1)) }
    private var modelName: String {
      models.indices.contains(currentModel) ? models[currentModel] : ""
    }
    private var local: Bool { portal.panel == .model || portal.panel == .attachments }
    private var thumb: CGFloat { min(180, max(48, configuration.thumbnailSize)) }
    private var attachmentHeight: Double { attachments.isEmpty ? 0 : Double(thumb + 16) }
    private var remaining: Int { max(0, configuration.importLimits.maxCount - attachments.count) }
    private var menuAvailable: Bool {
      configuration.showCamera || configuration.showPhotos || configuration.showFiles
        || configuration.showPlugins
    }
    // Separate result-builder and modifier types for the Apple SDK compiler.
    var body: some View { lifecycleSurface }
    private var morphSurface: some View {
      ComposerMorph(
        width: Double(availableWidth), expansion: expanded ? 1 : 0, textHeight: Double(textHeight),
        attachmentHeight: attachmentHeight, sendVisibility: ready || isGenerating ? 1 : 0,
        showMicrophone: configuration.showMicrophone, recordingVisibility: recorder.active ? 1 : 0
      ) { g, progress, sendProgress in
        surfaceLayers(g, progress: progress, sendProgress: sendProgress)
      }
    }
    private var animatedSurface: some View {
      morphSurface
      .background {
        GeometryReader { proxy in
          Color.clear.onAppear { availableWidth = proxy.size.width }.onChange(of: proxy.size.width)
          { _, w in availableWidth = w }
        }
      }
      .animation(motion, value: expanded).animation(motion, value: attachments.count).animation(
        motion, value: textHeight
      ).animation(motion, value: portal.panel).animation(motion, value: ready).animation(
        motion, value: isGenerating
      ).animation(motion, value: recorder.active)
    }
    private var pickerSurface: some View {
      animatedSurface
      .photosPicker(
        isPresented: $photoPicker, selection: $photos, maxSelectionCount: max(1, remaining),
        matching: configuration.includeVideos ? .any(of: [.images, .videos]) : .images
      )
      .onChange(of: photoPicker) { _, open in
        if !open && restorePickerFocus {
          focused = true
          restorePickerFocus = false
        }
      }
      .onChange(of: filePicker) { _, open in
        if !open && restorePickerFocus {
          focused = true
          restorePickerFocus = false
        }
      }
      .onChange(of: cameraPicker) { _, open in
        if !open && restorePickerFocus {
          focused = true
          restorePickerFocus = false
        }
      }
      .onChange(of: photos) { _, items in if !items.isEmpty { importPhotos(items) } }
      .fileImporter(
        isPresented: $filePicker, allowedContentTypes: [.item], allowsMultipleSelection: true,
        onCompletion: importFiles
      )
      .fullScreenCover(isPresented: $cameraPicker) {
        ComposerCamera { data in
          cameraPicker = false
          if let data { append(data, name: "Camera.jpg") }
        }.ignoresSafeArea()
      }
      .alert("Ошибка", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } }))
      {
        Button("OK") { error = nil }
      } message: {
        Text(error ?? "")
      }
    }
    private var accessibleSurface: some View {
      pickerSurface
      .accessibilityAction(.escape) {
        if portal.panel != .none {
          portal.dismiss()
        } else if recorder.active {
          recorder.cancel()
        } else {
          focused = false
        }
      }
      .onChange(of: focused) { _, new in if !new && portal.panel != .none { portal.dismiss() } }
      .onChange(of: attachments.count) { _, count in
        if count == 0 && portal.panel == .attachments { portal.dismiss() }
      }
      .onChange(of: models) { _, items in
        if !items.indices.contains(model) {
          model = max(0, min(model, items.count - 1))
          portal.dismiss()
        }
      }
    }
    private var lifecycleSurface: some View {
      accessibleSurface
      .onAppear {
        recorder.onError = { message in
          error = message
          focused = focusBeforeVoice
        }
      }
      .onDisappear {
        importTask?.cancel()
        importing = false
        recorder.cancel()
        recorder.onError = { _ in }
        portal.dismiss()
      }
      .onChange(of: scenePhase) { _, phase in
        if phase == .background {
          if configuration.privateInput { importTask?.cancel(); photos = []; restorePickerFocus = false }
          recorder.cancel()
          portal.dismiss()
        }
      }
    }
    private func surfaceLayers(_ g: ComposerGeometry, progress: Double, sendProgress: Double) -> some View {
      ZStack(alignment: .topLeading) {
        baseLayer(g, progress: progress, sendProgress: sendProgress)
        localPanels(g)
        recordingLayer(g)
        menuLayer(g)
      }
      .frame(height: CGFloat(g.height))
      .frame(maxWidth: .infinity)
    }
    private func baseLayer(_ g: ComposerGeometry, progress: Double, sendProgress: Double) -> some View {
      ZStack(alignment: .topLeading) { base(g, progress: progress, sendProgress: sendProgress) }
        .blur(radius: local && !reducedTransparency ? 6 : 0)
        .allowsHitTesting(!local && !recorder.active)
        .accessibilityHidden(local || recorder.active || portal.panel == .menu)
    }
    @ViewBuilder private func localPanels(_ g: ComposerGeometry) -> some View {
      if local {
        localBackdrop(g)
        if portal.panel == .model { positionedModelPanel(g) }
        if portal.panel == .attachments { positionedAttachmentPanel(g) }
      }
    }
    private func localBackdrop(_ g: ComposerGeometry) -> some View {
      let stops: [Gradient.Stop] = [
        .init(color: .clear, location: 0),
        .init(color: .black.opacity(0.25), location: 0.25),
        .init(color: .black, location: 0.8)
      ]
      let width: CGFloat = max(0, availableWidth - 2 * CGFloat(g.inset))
      let height: CGFloat = CGFloat(g.height)
      return RoundedRectangle(cornerRadius: CGFloat(g.radius))
        .fill(.regularMaterial)
        .mask(LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom))
        .opacity(reducedTransparency ? 0 : 0.8)
        .frame(width: width, height: height)
        .position(x: availableWidth / 2, y: height / 2)
        .allowsHitTesting(false)
    }
    private func positionedModelPanel(_ g: ComposerGeometry) -> some View {
      let width: CGFloat = max(1, availableWidth - 48)
      let y: CGFloat = max(46, CGFloat(g.height) - 43)
      let transition = AnyTransition.scale(scale: 0.92, anchor: .bottom).combined(with: .opacity)
      return modelSelector.frame(width: width)
        .position(x: availableWidth / 2, y: y)
        .transition(transition)
    }
    private func positionedAttachmentPanel(_ g: ComposerGeometry) -> some View {
      let width: CGFloat = max(1, availableWidth - 32)
      let y: CGFloat = max(48, CGFloat(g.height) - 51)
      let transition = AnyTransition.scale(scale: 0.95, anchor: .bottom).combined(with: .opacity)
      return attachmentPanel.frame(width: width)
        .position(x: availableWidth / 2, y: y)
        .transition(transition)
    }
    @ViewBuilder private func recordingLayer(_ g: ComposerGeometry) -> some View {
      if recorder.active {
        let width: CGFloat = max(1, availableWidth - 2 * CGFloat(g.inset) - 8)
        voiceBar.frame(width: width, height: 46)
          .background(surface, in: Capsule())
          .position(x: availableWidth / 2, y: CGFloat(g.plus.midY))
          .transition(.opacity)
      }
    }
    @ViewBuilder private func menuLayer(_ g: ComposerGeometry) -> some View {
      if portal.panel == .menu {
        Color.clear.contentShape(Rectangle()).onTapGesture { portal.dismiss() }
          .accessibilityHidden(true)
        if !hosted { positionedMenu(g) }
      }
    }
    private func positionedMenu(_ g: ComposerGeometry) -> some View {
      let width: CGFloat = min(260, max(1, availableWidth - 16))
      let height: CGFloat = CGFloat(portal.menuActions.count) * 58 + 16
      let x: CGFloat = min(CGFloat(g.inset) + width / 2, availableWidth - width / 2)
      let y: CGFloat = CGFloat(g.plus.midY) - height / 2 + 14
      let transition = AnyTransition.scale(scale: 0.16, anchor: .bottomLeading).combined(with: .opacity)
      return ComposerMenu(actions: portal.menuActions, glass: portal.useGlass, width: width)
        .position(x: x, y: y)
        .transition(transition)
        .zIndex(10)
    }
    @ViewBuilder private func base(_ g: ComposerGeometry, progress: Double, sendProgress: Double)
      -> some View
    {
      RoundedRectangle(cornerRadius: g.radius).fill(surface).overlay {
        RoundedRectangle(cornerRadius: g.radius).strokeBorder(
          .primary.opacity(0.06), lineWidth: 0.5)
      }.frame(width: max(0, availableWidth - CGFloat(2 * g.inset)), height: CGFloat(g.height))
        .position(x: availableWidth / 2, y: CGFloat(g.height / 2))
      if !attachments.isEmpty {
        placed(thumbnails(size: thumb, removable: !configuration.inputLocked), g.attachments).transition(.opacity)
      }
      placed(
        NativeText(
          text: $text, focused: $focused, height: $textHeight,
          placeholder: configuration.placeholder, expansion: progress,
          maxHeight: min(240, max(32, configuration.maxTextHeight)), privateInput: configuration.privateInput), g.text
      ).opacity(recorder.active ? 0 : 1).disabled(configuration.inputLocked)
      placed(
        action("plus", title: configuration.attachmentTitle) { toggleMenu() }.anchorPreference(
          key: PlusAnchor.self, value: .bounds
        ) { $0 }, g.plus
      ).opacity(menuAvailable && !recorder.active ? 1 : 0).disabled(
        !menuAvailable || recorder.pending || configuration.inputLocked)
      placed(
        Button {
          toggle(.model)
        } label: {
          HStack(spacing: 4) {
            if !configuration.modelPrefix.isEmpty {
              Text(configuration.modelPrefix).foregroundStyle(.primary)
            }
            Text(modelName).foregroundStyle(.secondary)
            Spacer(minLength: 0)
          }.font(.system(size: 15)).lineLimit(1).contentShape(Rectangle())
        }.buttonStyle(.plain), g.model
      ).opacity(
        configuration.showModel && !models.isEmpty && !recorder.active
          ? ComposerMotion.phase(progress, from: 0.52, to: 0.96) : 0
      ).allowsHitTesting(expanded && configuration.showModel && !models.isEmpty)
        .accessibilityHidden(!expanded || !configuration.showModel || models.isEmpty)
      placed(action("mic", title: configuration.voiceTitle) { beginVoice() }, g.mic).opacity(
        configuration.showMicrophone && !recorder.active ? 1 : 0
      ).disabled(!configuration.showMicrophone || recorder.pending || configuration.inputLocked)
      placed(
        Button(action: submitOrStop) {
          Image(systemName: isGenerating ? "stop.fill" : "arrow.up").font(
            .system(size: 18, weight: .semibold)
          ).foregroundStyle(.white).frame(width: 32, height: 32).background(
            configuration.accent, in: Circle()
          ).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(
          isGenerating ? configuration.stopTitle : configuration.sendTitle), g.send
      ).opacity(recorder.active ? 0 : sendProgress).allowsHitTesting(ready || isGenerating)
        .accessibilityHidden(!ready && !isGenerating).disabled(importing && !isGenerating)
    }
    private func placed<V: View>(_ view: V, _ f: ComposerGeometry.Frame) -> some View {
      view.frame(width: CGFloat(f.width), height: CGFloat(f.height)).position(
        x: CGFloat(f.midX), y: CGFloat(f.midY))
    }
    private func action(_ icon: String, title: String, perform: @escaping () -> Void) -> some View {
      Button(action: perform) {
        Image(systemName: icon).font(.system(size: 21, weight: .regular)).frame(
          maxWidth: .infinity, maxHeight: .infinity
        ).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel(title)
    }
    private func toggle(_ panel: ComposerPanel) {
      portal.animation = motion
      withAnimation(motion) { portal.panel = portal.panel == panel ? .none : panel }
    }
    private func toggleMenu() {
      guard !configuration.inputLocked else { return }
      if portal.panel == .menu {
        portal.dismiss()
        return
      }
      var items: [ComposerMenuAction] = []
      if configuration.showCamera {
        items.append(
          .init(
            id: "camera", icon: "camera", title: configuration.cameraTitle,
            run: {
              portal.dismiss()
              openCamera()
            }))
      }
      if configuration.showPhotos {
        items.append(
          .init(
            id: "photos", icon: "photo", title: configuration.photoTitle,
            run: {
              portal.dismiss()
              guard !importing else { return }
              guard remaining > 0 else {
                error = "Attachment limit reached"
                return
              }
              restorePickerFocus = focused
              photoPicker = true
            }))
      }
      if configuration.showFiles {
        items.append(
          .init(
            id: "files", icon: "doc", title: configuration.fileTitle,
            run: {
              portal.dismiss()
              guard !importing else { return }
              guard remaining > 0 else {
                error = "Attachment limit reached"
                return
              }
              restorePickerFocus = focused
              filePicker = true
            }))
      }
      if configuration.showPlugins {
        items.append(
          .init(
            id: "plugins", icon: "square.grid.2x2", title: configuration.pluginTitle,
            run: {
              portal.dismiss()
              onPlugins()
            }))
      }
      guard !items.isEmpty else { return }
      portal.menuActions = items
      portal.useGlass = configuration.useLiquidGlass
      toggle(.menu)
    }
    private func submitOrStop() {
      if isGenerating {
        onStop()
        return
      }
      guard ready, !importing else { return }
      let payload = ComposerSubmission(text: text, attachments: attachments, model: currentModel)
      guard canSubmit(payload) else { return }
      portal.dismiss()
      onSend(payload)
      withAnimation(motion) {
        if configuration.clearOnSend {
          text = ""
          attachments = []
        }
        if configuration.dismissKeyboardOnSend { focused = false }
      }
    }
    private func openCamera() {
      guard !configuration.inputLocked else { return }
      guard configuration.builtInCamera else {
        onCamera()
        return
      }
      guard remaining > 0 else {
        error = "Attachment limit reached"
        return
      }
      guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
        error = "Camera unavailable"
        return
      }
      guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else {
        error = "Missing NSCameraUsageDescription"
        return
      }
      Task { @MainActor in
        if await AVCaptureDevice.requestAccess(for: .video) {
          restorePickerFocus = focused
          cameraPicker = true
        } else {
          error = "Camera access denied"
        }
      }
    }
    private func beginVoice() {
      guard configuration.builtInRecording else {
        onVoice()
        return
      }
      portal.dismiss()
      focusBeforeVoice = focused
      recorder.start()
    }
    private var voiceBar: some View {
      HStack(spacing: 4) {
        Button {
          recorder.cancel()
          focused = focusBeforeVoice
        } label: {
          Image(systemName: "xmark").font(.system(size: 18, weight: .medium)).foregroundStyle(.red)
            .frame(width: 32, height: 32).background(.red.opacity(0.13), in: Circle()).frame(
              width: 44, height: 44)
        }.buttonStyle(.plain).accessibilityLabel(configuration.closeTitle)
        ComposerWave(levels: recorder.levels).foregroundStyle(.secondary)
        if !recorder.stopped {
          Button {
            recorder.stopCapture()
          } label: {
            Image(systemName: "stop.fill").font(.system(size: 14)).frame(width: 32, height: 32)
              .background(.primary.opacity(0.08), in: Circle()).frame(width: 44, height: 44)
          }.buttonStyle(.plain).accessibilityLabel(configuration.stopTitle)
        }
        Button {
          if let url = recorder.finish() { onVoiceRecording(url) }
          focused = focusBeforeVoice
        } label: {
          Image(systemName: "arrow.up").font(.system(size: 18, weight: .semibold)).foregroundStyle(
            .white
          ).frame(width: 32, height: 32).background(configuration.accent, in: Circle()).frame(
            width: 44, height: 44)
        }.buttonStyle(.plain).accessibilityLabel(configuration.sendTitle)
      }
    }
    private func thumbnails(size: CGFloat, removable: Bool) -> some View {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach(attachments) { item in
            ZStack(alignment: .topTrailing) {
              Button {
                if portal.panel != .attachments { toggle(.attachments) }
              } label: {
                Group {
                  if let image = item.preview {
                    Image(uiImage: image).resizable().scaledToFill()
                  } else {
                    VStack(spacing: 6) {
                      Image(systemName: "doc").font(.title2)
                      Text(item.name).font(.caption2).lineLimit(2)
                    }
                  }
                }.frame(width: size, height: size).clipped().background(surface).clipShape(
                  RoundedRectangle(cornerRadius: min(18, size / 6)))
              }.buttonStyle(.plain).accessibilityLabel(item.name)
              if removable {
                Button {
                  withAnimation(motion) { attachments.removeAll { $0.id == item.id } }
                } label: {
                  Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(
                    .white, .black.opacity(0.65)
                  ).frame(width: 34, height: 34)
                }.buttonStyle(.plain).accessibilityLabel("Remove \(item.name)")
              }
            }
          }
        }
      }
    }
    private var attachmentPanel: some View {
      VStack(alignment: .leading, spacing: 3) {
        thumbnails(size: 52, removable: !configuration.inputLocked).frame(height: 52)
        action("xmark", title: configuration.closeTitle) { portal.dismiss() }.frame(
          width: 44, height: 36)
      }
    }
    private var modelSelector: some View {
      VStack(spacing: 10) {
        HStack(spacing: 4) {
          Text(configuration.modelPrefix)
          Text(modelName).foregroundStyle(configuration.accent.opacity(0.8))
        }.font(.system(size: 20, weight: .medium))
        ComposerModelTrack(
          count: models.count, selection: Binding(get: { currentModel }, set: { model = $0 }),
          accent: configuration.accent, glass: configuration.useLiquidGlass,
          haptics: configuration.haptics, motion: motion, onDone: { portal.dismiss() })
      }
    }
    private func append(_ data: Data, name: String) {
      guard !configuration.inputLocked, !configuration.privateInput || scenePhase != .background else { return }
      let limits = configuration.importLimits
      let bytes = attachments.reduce(0) { $0 + $1.data.count }
      guard
        limits.permits(
          itemBytes: data.count, existingCount: attachments.count, existingBytes: bytes)
      else {
        error = "Attachment limit reached: \(name)"
        return
      }
      withAnimation(motion) { attachments.append(.init(name: name, data: data)) }
    }
    private func importPhotos(_ items: [PhotosPickerItem]) {
      guard !importing, !configuration.inputLocked, !configuration.privateInput || scenePhase != .background else {
        photos = []
        return
      }
      importing = true
      let selected = Array(items.prefix(remaining))
      photos = []
      importTask = Task { @MainActor in
        defer { importing = false }
        for (i, item) in selected.enumerated() {
          if Task.isCancelled { return }
          do {
            if configuration.privateInput && configuration.includeVideos {
              if let media = try await item.loadTransferable(type: ComposerBoundedMedia.self), !Task.isCancelled {
                append(media.data, name: "Media-\(i+1).\(media.ext)")
              } else if !Task.isCancelled { error = "Unable to read media" }
            } else if let data = try await item.loadTransferable(type: Data.self), !Task.isCancelled {
              append(data, name: "Photo-\(i+1)")
            } else if !Task.isCancelled { error = "Unable to read photo" }
          } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
      }
    }
    private func importFiles(_ result: Result<[URL], Error>) {
      guard !importing, !configuration.inputLocked, !configuration.privateInput || scenePhase != .background else { return }
      do {
        let selected = try result.get()
        if selected.count > remaining { error = "Attachment limit reached; only the first \(remaining) selected files will be imported" }
        let urls = Array(selected.prefix(remaining))
        importing = true
        let limit = configuration.importLimits.maxItemBytes
        importTask = Task { @MainActor in
          defer { importing = false }
          for url in urls {
            if Task.isCancelled { return }
            do {
              let data = try await Task.detached(priority: .userInitiated) { () throws -> Data in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values.isRegularFile == true, let size = values.fileSize, size <= limit else {
                  throw NSError(
                    domain: "NativeComposerKit", code: 2,
                    userInfo: [
                      NSLocalizedDescriptionKey: "File exceeds limit or is not a regular file"
                    ])
                }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let data =
                  try handle.read(upToCount: limit == Int.max ? Int.max : limit + 1) ?? Data()
                guard data.count <= limit else {
                  throw NSError(
                    domain: "NativeComposerKit", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "File exceeds limit"])
                }
                return data
              }.value
              if !Task.isCancelled { append(data, name: url.lastPathComponent) }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
          }
        }
      } catch { self.error = error.localizedDescription }
    }
  }

  /// One animatable vector drives the shell, persistent editor and button geometry.
  /// SwiftUI owns interruption/reversal; the system owns keyboard-safe-area motion.
  private struct ComposerMorph<Content: View>: View, Animatable {
    var width: Double
    var expansion: Double
    var textHeight: Double
    var attachmentHeight: Double
    var sendVisibility: Double
    var showMicrophone: Bool
    var recordingVisibility: Double
    var content: (ComposerGeometry, Double, Double) -> Content
    typealias Vector = AnimatablePair<
      AnimatablePair<Double, Double>, AnimatablePair<AnimatablePair<Double, Double>, Double>
    >
    var animatableData: Vector {
      get {
        .init(
          .init(expansion, textHeight),
          .init(.init(attachmentHeight, sendVisibility), recordingVisibility))
      }
      set {
        expansion = newValue.first.first
        textHeight = newValue.first.second
        attachmentHeight = newValue.second.first.first
        sendVisibility = newValue.second.first.second
        recordingVisibility = newValue.second.second
      }
    }
    var body: some View {
      let p = ComposerMotion.clamp(expansion)
      let s = ComposerMotion.clamp(sendVisibility)
      let g = ComposerGeometry(
        width: width, expansion: p, textHeight: textHeight, attachmentHeight: attachmentHeight,
        sendVisibility: s, showMicrophone: showMicrophone, recordingVisibility: recordingVisibility)
      content(g, p, s)
    }
  }
  private struct ComposerModelTrack: View {
    let count: Int
    @Binding var selection: Int
    let accent: Color
    let glass: Bool
    let haptics: Bool
    let motion: Animation
    let onDone: () -> Void
    @State private var drag: CGFloat?
    @State private var dismissTask: Task<Void, Never>?
    var body: some View {
      GeometryReader { geo in
        let width = max(1, geo.size.width - 20)
        let diameter: CGFloat = 40
        let travel = max(1, width - diameter - 6)
        let snap = count > 1 ? CGFloat(selection) / CGFloat(count - 1) : 0
        let fraction = drag ?? snap
        ZStack(alignment: .leading) {
          Capsule().fill(accent)
          HStack {
            ForEach(0..<max(1, count), id: \.self) { i in
              Circle().fill(.white.opacity(0.2)).frame(width: 10, height: 10)
              if i < max(1, count) - 1 { Spacer(minLength: 0) }
            }
          }.padding(.horizontal, 24)
          Circle().fill(.white).shadow(color: .black.opacity(0.14), radius: 3).frame(
            width: diameter, height: diameter
          ).offset(x: 3 + travel * fraction)
        }.frame(width: width, height: 46).padding(10).contentShape(Rectangle()).modifier(
          ComposerGlass(radius: 34, enabled: glass, interactive: true)
        )
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { value in
            dismissTask?.cancel()
            let position = CGFloat(
              ComposerMotion.clamp(Double((value.location.x - 10 - 3 - diameter / 2) / travel)))
            drag = position
            let next = ComposerMotion.snap(Double(position), count: count)
            if next != selection {
              selection = next
              if haptics { UISelectionFeedbackGenerator().selectionChanged() }
            }
          }.onEnded { _ in
            withAnimation(motion) { drag = nil }
            dismissTask = Task { @MainActor in
              try? await Task.sleep(nanoseconds: 140_000_000)
              if !Task.isCancelled { onDone() }
            }
          })
      }.frame(height: 66).onDisappear { dismissTask?.cancel() }.accessibilityLabel("Model")
        .accessibilityValue("\(selection+1) / \(count)").accessibilityAdjustableAction {
          direction in
          if direction == .increment {
            selection = min(max(0, count - 1), selection + 1)
          } else if direction == .decrement {
            selection = max(0, selection - 1)
          }
        }.accessibilityAction(.default) { onDone() }
    }
  }

  /// Read file representations rather than materializing an unbounded video in memory.
  private struct ComposerBoundedMedia: Transferable {
    let data: Data
    let ext: String
    static var transferRepresentation: some TransferRepresentation {
      FileRepresentation(importedContentType: .image) { received in try load(received.file) }
      FileRepresentation(importedContentType: .movie) { received in try load(received.file) }
    }
    private static func load(_ url: URL) throws -> Self {
      let limit = 10 * 1024 * 1024
      let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      guard attributes.isRegularFile == true, let size = attributes.fileSize, size > 0, size <= limit else { throw CocoaError(.fileReadUnknown) }
      let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
      let data = try handle.read(upToCount: limit + 1) ?? Data()
      guard !data.isEmpty, data.count <= limit else { throw CocoaError(.fileReadUnknown) }
      return Self(data: data, ext: url.pathExtension.lowercased())
    }
  }
#endif
