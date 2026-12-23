#if os(iOS)
  import SwiftUI
  import UIKit
  import PhotosUI
  import CoreTransferable
  import UniformTypeIdentifiers
  import AVFoundation
  import Combine
  import Foundation

  private enum ComposerFileRead {
    static let absoluteItemLimit = 50 * 1024 * 1024
    static func read(_ url: URL, limit: Int) throws -> Data {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      let cap = min(absoluteItemLimit, max(0, limit))
      guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= cap else {
        throw NSError(domain: "NativeComposerKit", code: 2, userInfo: [NSLocalizedDescriptionKey: "File exceeds limit or is not a regular file"])
      }
      let handle = try FileHandle(forReadingFrom: url)
      defer { try? handle.close() }
      var data = Data(); data.reserveCapacity(size)
      while data.count < size {
        try Task.checkCancellation()
        guard let chunk = try handle.read(upToCount: min(256 * 1024, size - data.count)), !chunk.isEmpty else {
          throw CocoaError(.fileReadCorruptFile)
        }
        data.append(chunk)
      }
      guard (try handle.read(upToCount: 1) ?? Data()).isEmpty else { throw CocoaError(.fileReadCorruptFile) }
      try Task.checkCancellation()
      return data
    }
  }

  private struct ComposerImportedPhoto: Transferable, Sendable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
      FileRepresentation(importedContentType: .image, shouldAttemptToOpenInPlace: false) { received in
        Self(data: try ComposerFileRead.read(received.file, limit: ComposerFileRead.absoluteItemLimit))
      }
    }
  }

  public struct NativeComposer: View {
    @Binding var text: String
    @Binding var attachments: [ComposerAttachment]
    @Binding var model: Int
    @Binding var focused: Bool
    var models: [String]
    var onSend: (ComposerSubmission) -> Void
    var onFiles: (() -> Void)?
    var onVoice: () -> Void
    var onPlugins: () -> Void
    var onPassword: () -> Void
    var onPhotos: (() -> Void)?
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
      onPlugins: @escaping () -> Void = {}, onPassword: @escaping () -> Void = {}, onPhotos: (() -> Void)? = nil, onCamera: @escaping () -> Void = {},
      onStop: @escaping () -> Void = {},
      onFiles: (() -> Void)? = nil,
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
      self.onFiles = onFiles
      self.onVoice = onVoice
      self.onPlugins = onPlugins
      self.onPassword = onPassword
      self.onPhotos = onPhotos
      self.onCamera = onCamera
      self.onStop = onStop
      self.onVoiceRecording = onVoiceRecording
      self.canSubmit = canSubmit
    }
    public var body: some View {
      ComposerSurface(
        text: $text, attachments: $attachments, model: $model, focused: $focused, models: models,
        configuration: configuration, isGenerating: isGenerating, portal: portal ?? localPortal,
        hosted: portal != nil, onSend: onSend, onVoice: onVoice, onPlugins: onPlugins, onPassword: onPassword, onPhotos: onPhotos,
        onCamera: onCamera, onStop: onStop, onFiles: onFiles, onVoiceRecording: onVoiceRecording, canSubmit: canSubmit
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
    let onPassword: () -> Void
    let onPhotos: (() -> Void)?
    let onCamera: () -> Void
    let onStop: () -> Void
    let onFiles: (() -> Void)?
    let onVoiceRecording: (URL) -> Void
    let canSubmit: (ComposerSubmission) -> Bool
    @StateObject private var recorder = ComposerRecorder()
    @StateObject private var dictation = ComposerDictation()
    @State private var revealDictation = false
    @State private var pendingDictationSend = false
    @State private var pendingDictationContext: String?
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
    @State private var importGeneration = UUID()
    @State private var cameraPermissionGeneration = UUID()
    @State private var attached = false
    @State private var textHeight: CGFloat = 32
    @State private var error: String?
    @State private var focusBeforeVoice = false
    @State private var restorePickerFocus = false
    @State private var availableWidth: CGFloat = 375
    @State private var attachmentSheet = false
    @State private var sheetActions: [ComposerMenuAction] = []
    @State private var pendingSheetAction: (() -> Void)?
    private var ready: Bool {
      !configuration.inputLocked && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty || configuration.hasProtectedAttachment)
    }
    private var expanded: Bool { focused || !attachments.isEmpty || !text.isEmpty }
    private var editorPrivate: Bool { configuration.privateInput && !configuration.allowPrivateTextSuggestions || configuration.hasProtectedAttachment }
    private var voiceAllowed: Bool {
      !configuration.secureEntry && !configuration.hasProtectedAttachment &&
        (!configuration.privateInput || configuration.allowPrivateOnDeviceDictation)
    }
    private var stableDockEnabled: Bool { configuration.useStableChatDock && !configuration.showModel }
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
        || configuration.showPlugins || configuration.showPassword || !configuration.extraActions.isEmpty
    }
    var body: some View {
      lifecycleSurface
    }
    // Separate opaque view types keep the compiler from solving the entire
    // layout, presentation modifiers and lifecycle callbacks in one expression.
    private var morphSurface: some View {
      ComposerMorph(
        width: Double(availableWidth), expansion: expanded ? 1 : 0, textHeight: Double(textHeight),
        attachmentHeight: attachmentHeight, sendVisibility: ready || isGenerating ? 1 : 0,
        showMicrophone: configuration.showMicrophone, recordingVisibility: recorder.active ? 1 : 0
      ) { g, progress, sendProgress in
        morphLayers(g, progress: progress, sendProgress: sendProgress)
      }
    }
    private func morphLayers(_ g: ComposerGeometry, progress: Double, sendProgress: Double) -> some View {
      ZStack(alignment: .topLeading) {
        baseLayer(g, progress: progress, sendProgress: sendProgress)
        if local {
          localBackdrop(g)
          if portal.panel == .model { positionedModel(g) }
          if portal.panel == .attachments { positionedAttachments(g) }
        }
        if recorder.active { positionedVoice(g) }
        if portal.panel == .menu { menuDismissLayer }
        if portal.panel == .menu && !hosted { positionedMenu(g) }
      }
      .frame(height: CGFloat(g.height))
      .frame(maxWidth: .infinity)
    }
    private func baseLayer(_ g: ComposerGeometry, progress: Double, sendProgress: Double) -> some View {
      ZStack(alignment: .topLeading) {
        base(g, progress: progress, sendProgress: sendProgress)
      }
      .blur(radius: local && !reducedTransparency ? 6 : 0)
      .allowsHitTesting(!local && !recorder.active)
      .accessibilityHidden(local || recorder.active || portal.panel == .menu)
    }
    private func localBackdrop(_ g: ComposerGeometry) -> some View {
      let stops: [Gradient.Stop] = [
        .init(color: .clear, location: 0),
        .init(color: .black.opacity(0.25), location: 0.25),
        .init(color: .black, location: 0.8)
      ]
      let gradient = LinearGradient(stops: stops, startPoint: .top, endPoint: .bottom)
      let width: CGFloat = max(0, availableWidth - CGFloat(2 * g.inset))
      return RoundedRectangle(cornerRadius: CGFloat(g.radius))
        .fill(.regularMaterial)
        .mask(gradient)
        .opacity(reducedTransparency ? 0 : 0.8)
        .frame(width: width, height: CGFloat(g.height))
        .position(x: availableWidth / 2, y: CGFloat(g.height / 2))
        .allowsHitTesting(false)
    }
    private func positionedModel(_ g: ComposerGeometry) -> some View {
      let width: CGFloat = max(1, availableWidth - 48)
      let y: CGFloat = max(46, CGFloat(g.height) - 43)
      let transition: AnyTransition = .scale(scale: 0.92, anchor: .bottom).combined(with: .opacity)
      return modelSelector.frame(width: width)
        .position(x: availableWidth / 2, y: y)
        .transition(transition)
    }
    private func positionedAttachments(_ g: ComposerGeometry) -> some View {
      let width: CGFloat = max(1, availableWidth - 32)
      let y: CGFloat = max(48, CGFloat(g.height) - 51)
      let transition: AnyTransition = .scale(scale: 0.95, anchor: .bottom).combined(with: .opacity)
      return attachmentPanel.frame(width: width)
        .position(x: availableWidth / 2, y: y)
        .transition(transition)
    }
    private func positionedVoice(_ g: ComposerGeometry) -> some View {
      let width: CGFloat = max(1, availableWidth - CGFloat(2 * g.inset) - 8)
      return voiceBar.frame(width: width, height: 46)
        .background(surface, in: Capsule())
        .position(x: availableWidth / 2, y: CGFloat(g.plus.midY))
        .transition(.opacity)
    }
    private var menuDismissLayer: some View {
      Color.clear.contentShape(Rectangle()).onTapGesture { portal.dismiss() }
        .accessibilityHidden(true)
    }
    private func positionedMenu(_ g: ComposerGeometry) -> some View {
      let w: CGFloat = min(260, max(1, availableWidth - 16))
      let h: CGFloat = CGFloat(portal.menuActions.count) * 58 + 16
      let x: CGFloat = min(CGFloat(g.inset) + w / 2, availableWidth - w / 2)
      let y: CGFloat = CGFloat(g.plus.midY) - h / 2 + 14
      let transition: AnyTransition = .scale(scale: 0.16, anchor: .bottomLeading).combined(with: .opacity)
      return ComposerMenu(actions: portal.menuActions, glass: portal.useGlass, width: w)
        .position(x: x, y: y)
        .transition(transition)
        .zIndex(10)
    }
    private var stableExpanded: Bool { expanded || configuration.hasProtectedAttachment || configuration.secureEntry }
    private var stableEditorHeight: CGFloat { max(stableExpanded ? 36 : 44, min(textHeight, configuration.maxTextHeight)) }
    private var stableSurface: some View {
      VStack(spacing: 4) {
        if !attachments.isEmpty {
          thumbnails(size: min(thumb, 84), removable: !configuration.inputLocked)
        }
        // One persistent editor. The controls move below it on focus; they never
        // compete with the text for width while the user is typing.
        ZStack(alignment: .topLeading) {
          NativeText(text: $text, focused: $focused, height: $textHeight,
                     placeholder: configuration.placeholder, expansion: 1,
                     maxHeight: min(240, max(32, configuration.maxTextHeight)),
                     privateInput: editorPrivate, secureEntry: configuration.secureEntry,
                     centeredSingleLine: !stableExpanded, singleLine: configuration.secureEntry, locked: configuration.inputLocked)
            .id(configuration.secureEntry)
            .frame(height: stableEditorHeight)
            .padding(.leading, stableExpanded ? 12 : (menuAvailable ? 48 : 12))
            .padding(.trailing, stableExpanded ? 12 : 48)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transaction { $0.animation = nil }
          stableControls
        }
        .frame(height: stableExpanded ? stableEditorHeight + 48 : 44)
      }
      .padding(4)
      .background { Color.clear.modifier(ComposerGlass(radius: 27, enabled: configuration.useLiquidGlass)) }
      .padding(.horizontal, 12)
      .padding(.vertical, 4)
      // No parent drag/tap recognizers over UITextView: UIKit owns selection and keyboard gestures.
      .sheet(isPresented: $attachmentSheet, onDismiss: {
        let action = pendingSheetAction
        pendingSheetAction = nil; sheetActions = []
        if !configuration.inputLocked && !isGenerating { action?() }
      }) {
        attachmentSheetContent
      }
    }
    private var attachmentSheetContent: some View {
        NavigationStack {
          ScrollView {
            VStack(spacing: 0) {
              ForEach(sheetActions) { item in
                Button {
                  pendingSheetAction = item.run
                  attachmentSheet = false
                } label: {
                  HStack(spacing: 14) {
                    Image(systemName: item.icon).font(.title3).frame(width: 32)
                    Text(item.title).font(.body)
                    Spacer()
                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                  }.padding(.horizontal, 20).frame(minHeight: 56).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if item.id != sheetActions.last?.id { Divider().padding(.leading, 66) }
              }
            }.padding(.vertical, 8)
          }.navigationTitle(configuration.attachmentTitle).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(configuration.closeTitle) { attachmentSheet = false } } }
        }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }
    private var stableControls: some View {
          HStack(alignment: .center, spacing: 4) {
          if menuAvailable {
            if configuration.compactAttachmentMenu && hosted {
              Button { softImpact(0.4); toggleMenu() } label: {
                Image(systemName: "plus").font(.system(size: 24, weight: .medium)).foregroundStyle(Color.primary)
                  .frame(width: 44, height: 44).contentShape(Rectangle())
              }.buttonStyle(.plain).accessibilityLabel(configuration.attachmentTitle)
                .anchorPreference(key: PlusAnchor.self, value: .bounds) { $0 }
                .disabled(configuration.inputLocked || importing || isGenerating)
            } else if configuration.inlineAttachmentMenu {
              Menu {
                ForEach(menuItems()) { item in Button(action: item.run) { Label(item.title, systemImage: item.icon) } }
              } label: { Image(systemName: "plus").font(.system(size: 24, weight: .medium)).foregroundStyle(Color.primary).frame(width: 44, height: 44).contentShape(Rectangle()) }
              .simultaneousGesture(TapGesture().onEnded { softImpact(0.4) })
              .accessibilityLabel(configuration.attachmentTitle).disabled(configuration.inputLocked || importing || isGenerating)
            } else {
              action("plus", title: configuration.attachmentTitle) { toggleMenu() }
                .frame(width: 44, height: 44).disabled(configuration.inputLocked || importing || isGenerating)
            }
          }
            if configuration.secureEntry {
              Image(systemName: "key.horizontal.fill").foregroundStyle(configuration.foregroundAccent)
                .accessibilityLabel(configuration.passwordTitle)
            }
            Spacer(minLength: 0)
          if configuration.showMicrophone && voiceAllowed && !isGenerating {
            action(configuration.microphoneSymbol, title: configuration.voiceTitle) { beginVoice() }
              .frame(width: 44, height: 44)
              .disabled(configuration.inputLocked || importing || dictation.pending || recorder.pending)
          }
          if !configuration.showMicrophone || !voiceAllowed || ready || isGenerating {
          Button(action: submitOrStop) {
            Image(systemName: isGenerating ? "stop.fill" : "arrow.up")
              .font(.system(size: 18, weight: .semibold))
              .foregroundStyle(configuration.sendForeground)
              .frame(width: 34, height: 34)
              .background(configuration.accent, in: Circle())
              .opacity(isGenerating || ready ? 1 : 0.30)
              .frame(width: 44, height: 44)
              .contentShape(Rectangle())
          }.buttonStyle(.plain)
            .accessibilityLabel(isGenerating ? configuration.stopTitle : configuration.sendTitle)
            .disabled(!isGenerating && (!ready || importing || !canSubmit(.init(text: text, attachments: attachments, model: currentModel))))
          }
          }
          .frame(height: 44)
          .frame(maxHeight: .infinity, alignment: .bottom)
    }
    @ViewBuilder private var normalSurface: some View {
      if stableDockEnabled { stableSurface } else { morphSurface }
    }
    private var voicePanelVisible: Bool { dictation.active || dictation.pending || (stableDockEnabled && recorder.active) }
    private var animatedSurface: some View {
      ZStack(alignment: .bottom) {
        normalSurface
          .opacity(voicePanelVisible ? 0 : 1)
          .allowsHitTesting(!voicePanelVisible)
          .accessibilityHidden(voicePanelVisible)
          .frame(height: voicePanelVisible ? 0 : nil)
        if dictation.active || dictation.pending {
          dictationPanel.transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
        } else if stableDockEnabled && recorder.active {
          voiceBar.padding(4)
            .background { Color.clear.modifier(ComposerGlass(radius: 27, enabled: configuration.useLiquidGlass)) }
            .padding(.horizontal, 12).padding(.vertical, 4).transition(.opacity)
        }
      }
      .background {
        GeometryReader { proxy in
          Color.clear.onAppear { availableWidth = proxy.size.width }.onChange(of: proxy.size.width) { _, w in availableWidth = w }
        }
      }
      .animation(stableDockEnabled ? nil : motion, value: expanded).animation(motion, value: attachments.count)
      .animation(stableDockEnabled ? nil : motion, value: textHeight).animation(motion, value: portal.panel)
      .animation(stableDockEnabled ? nil : motion, value: ready).animation(motion, value: isGenerating)
      .animation(motion, value: recorder.active).animation(motion, value: voicePanelVisible)
      .animation(motion, value: revealDictation)
    }
    private var photoPickerSurface: some View {
      animatedSurface
      .photosPicker(
        isPresented: $photoPicker, selection: $photos, maxSelectionCount: max(1, remaining),
        matching: .images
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
    }
    private var filePickerSurface: some View {
      photoPickerSurface
      .fileImporter(
        isPresented: $filePicker, allowedContentTypes: [.item], allowsMultipleSelection: true,
        onCompletion: importFiles
      )
    }
    private var pickerSurface: some View {
      filePickerSurface
      .sheet(isPresented: Binding(get: { cameraPicker && configuration.compactCamera }, set: { if !$0 { cameraPicker = false } })) {
        ComposerCompactCamera { data in
          cameraPicker = false
          if let data { importCamera(data) }
        }.presentationDetents([.fraction(0.60)]).presentationDragIndicator(.hidden).presentationCornerRadius(30)
      }
      .fullScreenCover(isPresented: Binding(get: { cameraPicker && !configuration.compactCamera }, set: { if !$0 { cameraPicker = false } })) {
        ComposerCamera { data in
          cameraPicker = false
          if let data { importCamera(data) }
        }.ignoresSafeArea()
      }
    }
    private var alertSurface: some View {
      pickerSurface
      .alert(configuration.localize("Error"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } }))
      {
        Button(configuration.localize("OK")) { error = nil }
      } message: {
        Text(configuration.localize(error ?? ""))
      }
    }
    private var focusLifecycleSurface: some View {
      alertSurface
      .accessibilityAction(.escape) {
        if portal.panel != .none {
          portal.dismiss()
        } else if dictation.active || dictation.pending {
          cancelDictation()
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
    private var dictationLifecycleSurface: some View {
      focusLifecycleSurface
      .onChange(of: configuration.dictationContextID) { _, _ in
        cancelImports(); cameraPermissionGeneration = UUID(); cameraPicker = false
        dictation.cancel(); recorder.cancel(); pendingDictationSend = false; revealDictation = false
        if configuration.compactAttachmentMenu && portal.panel == .menu { portal.dismiss() }
      }
      .onChange(of: pendingDictationSend) { _, send in
        if send {
          pendingDictationSend = false
          let matches = pendingDictationContext == configuration.dictationContextID
          pendingDictationContext = nil
          if matches && scenePhase == .active && !isGenerating && voiceAllowed && configuration.showMicrophone { submitOrStop() }
        }
      }
      .onChange(of: configuration.inputLocked) { _, locked in
        if locked {
          cancelImports(); cameraPermissionGeneration = UUID(); cameraPicker = false
          dictation.cancel(); recorder.cancel(); pendingDictationSend = false; revealDictation = false
          if configuration.compactAttachmentMenu && portal.panel == .menu { portal.dismiss() }
        }
      }
    }
    private var voiceAvailabilitySurface: some View {
      dictationLifecycleSurface
      .onChange(of: voiceAllowed) { _, allowed in
        if !allowed { dictation.cancel(); recorder.cancel(); pendingDictationSend = false; revealDictation = false }
      }
      .onChange(of: configuration.showMicrophone) { _, visible in
        if !visible { dictation.cancel(); recorder.cancel(); pendingDictationSend = false; revealDictation = false }
      }
      .onChange(of: isGenerating) { _, generating in
        if generating {
          dictation.cancel(); recorder.cancel(); pendingDictationSend = false; revealDictation = false
          if configuration.compactAttachmentMenu && portal.panel == .menu { portal.dismiss() }
        }
      }
      .onChange(of: dictation.active) { _, active in
        if active { focused = false; softImpact(0.55) }
        configuration.onDictationActivity(active, 0)
      }
      .onChange(of: dictation.levels) { _, levels in
        guard dictation.active else { return }
        configuration.onDictationActivity(true, min(1, max(0, Double(levels.last ?? 0))))
      }
      .onDisappear { configuration.onDictationActivity(false, 0) }
      .onChange(of: text) { _, new in
        if (dictation.active || dictation.pending) && new != dictation.draft.original {
          dictation.cancel(); revealDictation = false
        }
      }
    }
    // Keep the SDK-specific payload parsing and the side effects outside the
    // generic SwiftUI expression. AVAudioSession delivers the type as NSNumber.
    private func handleAudioInterruption(_ event: Notification) {
      guard let info = event.userInfo else { return }
      guard let number = info[AVAudioSessionInterruptionTypeKey] as? NSNumber else { return }
      let rawValue: UInt = number.uintValue
      let began: UInt = AVAudioSession.InterruptionType.began.rawValue
      guard rawValue == began else { return }
      if voiceAllowed && scenePhase == .active {
        dictation.interrupt()
      } else {
        dictation.cancel()
      }
      recorder.cancel()
    }
    private var interruptionSurface: some View {
      let publisher: NotificationCenter.Publisher = NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
      return voiceAvailabilitySurface.onReceive(publisher, perform: handleAudioInterruption)
    }
    private var lifecycleSurface: some View {
      interruptionSurface
      .onAppear {
        attached = true
        recorder.onError = { message in
          error = message
          focused = focusBeforeVoice
        }
      }
      .onDisappear {
        attached = false; cameraPermissionGeneration = UUID()
        cancelImports()
        recorder.cancel()
        dictation.cancel(); pendingDictationSend = false; revealDictation = false
        recorder.onError = { _ in }
        portal.dismiss()
      }
      .onChange(of: scenePhase) { _, phase in
        if phase != .active && configuration.compactAttachmentMenu && portal.panel == .menu { portal.dismiss() }
        if phase == .background {
          cancelImports(); cameraPermissionGeneration = UUID()
          if configuration.privateInput { photos = []; restorePickerFocus = false; cameraPicker = false; photoPicker = false; filePicker = false }
          dictation.cancel(); pendingDictationSend = false; revealDictation = false
          recorder.cancel()
          pendingSheetAction = nil; attachmentSheet = false
          portal.dismiss()
        }
      }
    }
    @ViewBuilder private func base(_ g: ComposerGeometry, progress: Double, sendProgress: Double)
      -> some View
    {
      // On iOS 26 this is Apple's native glass renderer, not a painted material.
      Color.clear.frame(width: max(0, availableWidth - CGFloat(2 * g.inset)), height: CGFloat(g.height))
        .modifier(ComposerGlass(radius: CGFloat(g.radius), enabled: configuration.useLiquidGlass, interactive: true))
        .allowsHitTesting(false)
        .position(x: availableWidth / 2, y: CGFloat(g.height / 2))
      if !attachments.isEmpty {
        placed(thumbnails(size: thumb, removable: !configuration.inputLocked), g.attachments).transition(.opacity)
      }
      placed(
        NativeText(
          text: $text, focused: $focused, height: $textHeight,
          placeholder: configuration.placeholder, expansion: progress,
          maxHeight: min(240, max(32, configuration.maxTextHeight)), privateInput: editorPrivate, locked: configuration.inputLocked), g.text,
        transitionPart: .text
      ).opacity(recorder.active ? 0 : 1)
      placed(
        action("plus", title: configuration.attachmentTitle) { softImpact(0.4); toggleMenu() }.anchorPreference(
          key: PlusAnchor.self, value: .bounds
        ) { $0 }, g.plus
      ).opacity(menuAvailable && !recorder.active ? 1 : 0).disabled(
        !menuAvailable || recorder.pending || configuration.inputLocked)
      placed(modelControl, g.model
      ).opacity(
        configuration.showModel && !models.isEmpty && !recorder.active
          ? ComposerMotion.phase(progress, from: 0.52, to: 0.96) : 0
      ).allowsHitTesting(expanded && configuration.showModel && !models.isEmpty && !configuration.inputLocked)
        .accessibilityHidden(!expanded || !configuration.showModel || models.isEmpty)
      placed(action(configuration.microphoneSymbol, title: configuration.voiceTitle) { beginVoice() }, g.mic).opacity(
        configuration.showMicrophone && !recorder.active ? 1 : 0
      ).disabled(!configuration.showMicrophone || recorder.pending || configuration.inputLocked)
      placed(
        Button(action: submitOrStop) {
          Image(systemName: isGenerating ? "stop.fill" : "arrow.up").font(
            .system(size: 18, weight: .semibold)
          ).foregroundStyle(configuration.sendForeground).frame(width: 32, height: 32).background(
            configuration.accent, in: Circle()
          ).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(
          isGenerating ? configuration.stopTitle : configuration.sendTitle), g.send
      ).opacity(recorder.active ? 0 : sendProgress).allowsHitTesting(ready || isGenerating)
        .accessibilityHidden(!ready && !isGenerating)
        .disabled(!isGenerating && (importing || !canSubmit(.init(text: text, attachments: attachments, model: currentModel))))
    }
    private var modelLabel: some View {
      HStack(spacing: 4) {
        if !configuration.modelPrefix.isEmpty { Text(configuration.modelPrefix).foregroundStyle(.primary) }
        Text(modelName).foregroundStyle(.secondary)
        if configuration.useSystemModelMenu { Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.secondary) }
        Spacer(minLength: 0)
      }.font(.system(size: 15)).lineLimit(1).contentShape(Rectangle())
    }
    @ViewBuilder private var modelControl: some View {
      if configuration.useSystemModelMenu {
        Menu {
          ForEach(Array(models.enumerated()), id: \.offset) { entry in
            Button { if models.indices.contains(entry.offset), models[entry.offset] == entry.element { model = entry.offset } } label: {
              if entry.offset == currentModel { Label(entry.element, systemImage: "checkmark") }
              else { Text(entry.element) }
            }
          }
        } label: { modelLabel }.buttonStyle(.plain).disabled(configuration.inputLocked)
      } else {
        Button { toggle(.model) } label: { modelLabel }.buttonStyle(.plain).disabled(configuration.inputLocked)
      }
    }
    private func placed<V: View>(_ view: V, _ f: ComposerGeometry.Frame, transitionPart: ComposerTransitionPart? = nil) -> some View {
      let sized = view.frame(width: CGFloat(f.width), height: CGFloat(f.height))
      return Group {
        if let transitionPart {
          sized.composerTransitionFrame(transitionPart, enabled: configuration.reportsTransitionFrames && !recorder.active && !dictation.active)
        } else { sized }
      }.position(x: CGFloat(f.midX), y: CGFloat(f.midY))
    }
    private func action(_ icon: String, title: String, perform: @escaping () -> Void) -> some View {
      Button(action: perform) {
        Image(systemName: icon).font(.system(size: 21, weight: .regular)).frame(
          maxWidth: .infinity, maxHeight: .infinity
        ).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel(title)
    }
    private func toggle(_ panel: ComposerPanel) {
      guard !configuration.inputLocked else { return }
      portal.animation = motion
      withAnimation(motion) { portal.panel = portal.panel == panel ? .none : panel }
    }
    private func menuItems() -> [ComposerMenuAction] {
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
              if let onPhotos { onPhotos(); return }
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
            id: "files", icon: configuration.compactAttachmentMenu ? "paperclip" : "doc", title: configuration.fileTitle,
            run: {
              portal.dismiss()
              if let onFiles { onFiles(); return }
              guard !importing else { return }
              guard remaining > 0 else {
                error = "Attachment limit reached"
                return
              }
              restorePickerFocus = focused
              filePicker = true
            }))
      }
      if configuration.showPassword {
        items.append(.init(id: "password", icon: "key.horizontal.fill", title: configuration.passwordTitle, run: { portal.dismiss(); onPassword() }))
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
      for action in configuration.extraActions {
        items.append(.init(id: action.id, icon: action.icon, title: action.title, run: { portal.dismiss(); action.run() }))
      }
      return items
    }
    private func toggleMenu() {
      if portal.panel == .menu { portal.dismiss(); return }
      guard !configuration.inputLocked, !isGenerating, !importing, scenePhase == .active else { return }
      let items = menuItems()
      guard !items.isEmpty else { return }
      if stableDockEnabled && !(configuration.compactAttachmentMenu && hosted) {
        pendingSheetAction = nil; sheetActions = items
        focused = false; attachmentSheet = true
        return
      }
      portal.menuActions = items
      portal.compactMenu = configuration.compactAttachmentMenu && stableDockEnabled && hosted
      portal.useGlass = configuration.useLiquidGlass
      toggle(.menu)
    }
    private func submitOrStop() {
      if isGenerating {
        if configuration.haptics { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
        onStop()
        return
      }
      guard ready, !importing else { return }
      let payload = ComposerSubmission(text: text, attachments: attachments, model: currentModel)
      guard canSubmit(payload) else { return }
      softImpact(0.65)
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
        error = "Camera permission is not configured."
        return
      }
      let token = UUID(); cameraPermissionGeneration = token
      Task { @MainActor in
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        guard cameraPermissionGeneration == token, attached, scenePhase != .background, !configuration.inputLocked else { return }
        if granted {
          restorePickerFocus = focused
          cameraPicker = true
        } else {
          error = "Camera access denied"
        }
      }
    }
    private func softImpact(_ intensity: CGFloat = 0.5) {
      guard configuration.haptics else { return }
      UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: intensity)
    }
    private func beginVoice() {
      guard !configuration.inputLocked, configuration.showMicrophone, voiceAllowed, !isGenerating, !importing, !dictation.active, !dictation.pending, !recorder.active, !recorder.pending else { return }
      portal.dismiss()
      focusBeforeVoice = focused
      if configuration.builtInRecording && !configuration.privateInput {
        softImpact(); recorder.start(); return
      }
      guard configuration.builtInDictation else { softImpact(); onVoice(); return }
      softImpact(0.4)
      focused = false
      revealDictation = !text.isEmpty
      dictation.start(original: text, locale: configuration.dictationLocale,
        allowsNetwork: configuration.allowsNetworkDictation && !configuration.privateInput, haptics: configuration.haptics,
        onFinish: { value, send in
          withAnimation(motion) { text = value; revealDictation = false }
          if send { pendingDictationContext = configuration.dictationContextID; pendingDictationSend = true }
          else if focusBeforeVoice && scenePhase == .active { focused = true }
        }, onError: { message in error = message; if focusBeforeVoice && scenePhase == .active { focused = true } })
    }
    private func cancelDictation() {
      softImpact()
      dictation.cancel()
      pendingDictationSend = false
      revealDictation = false
      if focusBeforeVoice && scenePhase == .active { focused = true }
    }
    private var dictationPreviewHeight: CGFloat {
      let width = max(1, availableWidth - 72)
      let font = UIFont.preferredFont(forTextStyle: .body)
      let size = (dictation.draft.text as NSString).boundingRect(
        with: CGSize(width: width, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil)
      return min(max(40, configuration.dictationPreviewMaxHeight), max(32, ceil(size.height) + 10))
    }
    private var dictationPanel: some View {
      VStack(spacing: 0) {
        if !attachments.isEmpty {
          thumbnails(size: min(thumb, 76), removable: false).frame(height: min(thumb, 76))
            .padding(8).allowsHitTesting(false)
        }
        if revealDictation {
          ScrollViewReader { proxy in
            ScrollView {
              VStack(alignment: .leading, spacing: 0) {
                if dictation.draft.text.isEmpty {
                  Text(configuration.dictationTitle).foregroundStyle(.secondary)
                } else {
                  (Text(dictation.draft.stableText).foregroundColor(.secondary) +
                   Text(dictation.draft.changing).foregroundColor(configuration.foregroundAccent))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Color.clear.frame(height: 1).id("dictationEnd")
              }.font(.body).padding(.horizontal, 16).padding(.top, 8)
            }.onChange(of: dictation.draft.hypothesis) { _, _ in proxy.scrollTo("dictationEnd", anchor: .bottom) }
              .onAppear { proxy.scrollTo("dictationEnd", anchor: .bottom) }
          }.frame(height: dictationPreviewHeight)
        }
        HStack(spacing: 2) {
          Button(action: cancelDictation) {
            Image(systemName: "xmark").font(.system(size: 17, weight: .medium))
              .foregroundStyle(.primary).frame(width: 32, height: 32)
              .background(.primary.opacity(0.07), in: Circle()).frame(width: 44, height: 44)
          }.buttonStyle(.plain).accessibilityLabel(configuration.closeTitle)
          Text(voiceDuration(dictation.elapsed)).font(.caption.monospacedDigit())
            .foregroundStyle(.secondary).fixedSize()
          Button {
            softImpact(0.4)
            withAnimation(motion) { revealDictation.toggle() }
          } label: {
            Group {
              if dictation.pending { ProgressView().controlSize(.small) }
              else { ComposerWave(levels: dictation.levels).foregroundStyle(configuration.foregroundAccent) }
            }.frame(maxWidth: .infinity).frame(height: 44).contentShape(Rectangle())
          }.buttonStyle(.plain).disabled(dictation.pending)
            .accessibilityLabel(revealDictation ? configuration.dictationHideTitle : configuration.dictationRevealTitle)
          Button {
            softImpact(0.55); dictation.finish(send: false)
          } label: {
            Group {
              if dictation.finishing { ProgressView().controlSize(.small) }
              else { Image(systemName: "stop.fill").font(.system(size: 14, weight: .semibold)) }
            }.frame(width: 32, height: 32).background(.primary.opacity(0.07), in: Circle())
              .frame(width: 44, height: 44)
          }.buttonStyle(.plain).disabled(dictation.finishing || dictation.pending).accessibilityLabel(configuration.dictationFinishTitle)
          Button {
            softImpact(0.65); dictation.finish(send: true)
          } label: {
            Image(systemName: "arrow.up").font(.system(size: 18, weight: .semibold))
              .foregroundStyle(configuration.sendForeground).frame(width: 32, height: 32)
              .background(configuration.accent, in: Circle()).frame(width: 44, height: 44)
          }.buttonStyle(.plain).disabled(dictation.finishing || dictation.pending || isGenerating || importing)
            .accessibilityLabel(configuration.sendTitle)
        }.padding(.horizontal, 1).frame(height: 46)
      }
      .padding(4)
      .background { Color.clear.modifier(ComposerGlass(radius: 27, enabled: configuration.useLiquidGlass)) }
      .padding(.horizontal, stableDockEnabled ? 12 : 20)
      .padding(.vertical, 4)
      .accessibilityElement(children: .contain)
      .accessibilityLabel(dictation.finishing ? configuration.dictationWaitingTitle : configuration.dictationTitle)
    }
    private func voiceDuration(_ elapsed: TimeInterval) -> String {
      let seconds = max(0, Int(elapsed))
      return String(format: "%d:%02d", seconds / 60, seconds % 60)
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
        Text(voiceDuration(recorder.elapsed)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        ComposerWave(levels: recorder.levels).foregroundStyle(configuration.foregroundAccent)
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
            configuration.sendForeground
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
                if !stableDockEnabled && portal.panel != .attachments { toggle(.attachments) }
              } label: {
                Group {
                  if let image = item.preview {
                    if stableDockEnabled { Image(uiImage: image).resizable().scaledToFit() }
                    else { Image(uiImage: image).resizable().scaledToFill() }
                  } else {
                    VStack(spacing: 6) {
                      Image(systemName: "doc").font(.title2)
                      Text(item.name).font(.caption2).lineLimit(2)
                    }
                  }
                }.frame(width: size, height: size).clipped().background(surface).clipShape(
                  RoundedRectangle(cornerRadius: min(18, size / 6)))
              }.buttonStyle(.plain).accessibilityLabel(item.name)
                .composerTransitionFrame(.attachment(item.id), enabled: configuration.reportsTransitionFrames && size == thumb && portal.panel == .none)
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
          Text(modelName).foregroundStyle(configuration.foregroundAccent)
        }.font(.system(size: 20, weight: .medium))
        ComposerModelTrack(
          count: models.count, selection: Binding(get: { currentModel }, set: { model = $0 }),
          accent: configuration.accent, thumb: configuration.sendForeground, glass: configuration.useLiquidGlass,
          haptics: configuration.haptics, motion: motion, onDone: { portal.dismiss() })
      }
    }
    private func append(_ data: Data, name: String, token: UUID) async {
      guard attached, !configuration.inputLocked, scenePhase != .background, importGeneration == token,
            data.count > 0, data.count <= ComposerFileRead.absoluteItemLimit else { return }
      let limits = configuration.importLimits
      let bytes = attachments.reduce(0) { $0 + $1.data.count }
      guard limits.permits(itemBytes: data.count, existingCount: attachments.count, existingBytes: bytes) else {
        error = "Attachment limit reached"; return
      }
      // ImageIO decode must not block keyboard layout, camera dismissal or scrolling.
      let worker = Task.detached(priority: .utility) { ComposerAttachment.thumbnailCG(data) }
      let preview = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
      guard !Task.isCancelled, attached, !configuration.inputLocked, scenePhase != .background,
            importGeneration == token else { return }
      let currentBytes = attachments.reduce(0) { $0 + $1.data.count }
      guard limits.permits(itemBytes: data.count, existingCount: attachments.count, existingBytes: currentBytes) else {
        error = "Attachment limit reached"; return
      }
      let item = ComposerAttachment(name: name, data: data, preparedPreview: preview.map { UIImage(cgImage: $0) })
      withAnimation(motion) { attachments.append(item) }
    }
    private func importCamera(_ data: Data) {
      guard attached, !importing, !configuration.inputLocked, scenePhase != .background else { return }
      importing = true
      let token = UUID(); importGeneration = token
      importTask = Task { @MainActor in
        defer { if importGeneration == token { importing = false; importTask = nil } }
        await append(data, name: "Camera.jpg", token: token)
      }
    }
    private func cancelImports() {
      importGeneration = UUID(); importTask?.cancel(); importTask = nil; importing = false
    }
    private func importPhotos(_ items: [PhotosPickerItem]) {
      guard attached, !importing, !configuration.inputLocked, scenePhase != .background else { photos = []; return }
      importing = true
      let selected = Array(items.prefix(remaining)), token = UUID()
      importGeneration = token; photos = []
      importTask = Task { @MainActor in
        defer { if importGeneration == token { importing = false; importTask = nil } }
        for (i, item) in selected.enumerated() {
          guard !Task.isCancelled, importGeneration == token else { return }
          do {
            let photo = try await item.loadTransferable(type: ComposerImportedPhoto.self)
            guard !Task.isCancelled, importGeneration == token, attached else { return }
            if let photo { await append(photo.data, name: "Photo-\(i+1)", token: token) }
            else { error = "Unable to read photo" }
          } catch { if !Task.isCancelled, importGeneration == token { self.error = error.localizedDescription } }
        }
      }
    }
    private func importFiles(_ result: Result<[URL], Error>) {
      guard attached, !importing, !configuration.inputLocked, scenePhase != .background else { return }
      do {
        let urls = Array(try result.get().prefix(remaining)), token = UUID()
        importing = true; importGeneration = token
        let limit = configuration.importLimits.maxItemBytes
        importTask = Task { @MainActor in
          defer { if importGeneration == token { importing = false; importTask = nil } }
          for url in urls {
            guard !Task.isCancelled, importGeneration == token else { return }
            do {
              let job = Task.detached(priority: .userInitiated) { try ComposerFileRead.read(url, limit: limit) }
              let data = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
              guard !Task.isCancelled, importGeneration == token, attached else { return }
              await append(data, name: url.lastPathComponent, token: token)
            } catch { if !Task.isCancelled, importGeneration == token { self.error = error.localizedDescription } }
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
    let thumb: Color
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
              Circle().fill(thumb.opacity(0.35)).frame(width: 10, height: 10)
              if i < max(1, count) - 1 { Spacer(minLength: 0) }
            }
          }.padding(.horizontal, 24)
          Circle().fill(thumb).shadow(color: .black.opacity(0.14), radius: 3).frame(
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
#endif
