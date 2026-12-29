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
    @State private var pendingDictationContext: InputIdentity?
    @State private var activeDictationContext: InputIdentity?
    @State private var pendingRemoval: UUID?
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.accessibilityReduceTransparency) private var reducedTransparency
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSize
    @ScaledMetric(relativeTo: .body) private var emptyLineHeight: CGFloat = 21
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var pickerSession = ComposerPickerSession()
    @State private var photos: [PhotosPickerItem] = []
    @State private var photoPicker = false
    @State private var filePicker = false
    @State private var cameraPicker = false
    @State private var importing = false
    @State private var importFailure: String?
    @State private var activation = ComposerActivationGate()
    @State private var importTask: Task<Void, Never>?
    @State private var importGeneration = UUID()
    @State private var cameraPermissionGeneration = UUID()
    @State private var cameraPermissionTask: Task<Void, Never>?
    @State private var cameraRequest: ComposerCameraRequest<EditorIdentity>?
    @State private var attached = false
    @State private var markedInput = false
    @State private var textHeight: CGFloat = 32
    @State private var error: String?
    @State private var focusBeforeVoice = false
    @State private var pickerReturn = ComposerPickerReturn<EditorIdentity>()
    @State private var restoreSheetFocus = false
    @State private var availableWidth: CGFloat = 375
    @State private var attachmentSheet = false
    @State private var sheetActions: [ComposerMenuAction] = []
    @State private var pendingSheetAction: String?
    @State private var actionGeneration = UUID()
    private struct EditorIdentity: Hashable {
      let context: String?
      let secure: Bool
      let background: Bool
    }
    // Keep the same native editor throughout a reply, including streaming and
    // cancellation. Discard its undo stack and unfinished IME across contexts.
    private var editorIdentity: EditorIdentity {
      EditorIdentity(context: configuration.dictationContextID, secure: configuration.secureEntry,
                     background: configuration.privateInput && scenePhase == .background)
    }
    // Replacing the actual text buffer resets the native undo stack and IME,
    // but must not tear down the picker session, camera or subsequent transfers.
    private struct InputIdentity: Hashable {
      let editor: EditorIdentity
      let buffer: ComposerDraftContent.Buffer
    }
    private var inputIdentity: InputIdentity {
      InputIdentity(editor: editorIdentity, buffer: content.buffer)
    }
    private var holdsEditor: Bool { content.buffer.holdsEditor(attachmentActive: attachmentActivity) }
    private var blocksPickerFocus: Bool { returningFromPicker || holdsEditor }
    private var editorLocked: Bool { configuration.inputLocked || holdsEditor }
    private var returningFromPicker: Bool {
      photoPicker || filePicker || pickerSession.source == .files
    }
    private var attachmentActivity: Bool {
      importing || returningFromPicker || !photos.isEmpty || cameraRequest != nil
    }
    private var content: ComposerDraftContent {
      ComposerDraftContent(text: text, hasFiles: !attachments.isEmpty,
                           hasProtectedCard: configuration.hasProtectedAttachment)
    }
    private var hasSubmission: Bool { content.hasSubmission }
    private var validatedSubmission: ComposerSubmission? {
      let available = attached && scenePhase == .active && !configuration.inputLocked && !markedInput && !isGenerating &&
        !attachmentActivity && !voicePanelVisible && !recorder.active && !recorder.pending &&
        !attachmentSheet && pendingSheetAction == nil && pendingRemoval == nil && portal.panel == .none && error == nil
      return content.validated(when: available, make: { raw in
        ComposerSubmission(text: raw, attachments: attachments, model: currentModel)
      }, canSubmit: canSubmit)
    }
    private var ready: Bool { validatedSubmission != nil }
    private var primaryEnabled: Bool {
      ComposerActivationGate.primaryEnabled(generating: isGenerating, stopping: configuration.isStopping, ready: ready)
    }
    private var expanded: Bool { focused || !attachments.isEmpty || !text.isEmpty }
    private var editorPrivate: Bool { configuration.privateInput && !configuration.allowPrivateTextSuggestions || configuration.hasProtectedAttachment }
    private var voiceAllowed: Bool {
      !configuration.secureEntry && !configuration.hasProtectedAttachment &&
        (!configuration.privateInput || configuration.allowPrivateOnDeviceDictation)
    }
    private var stableDockEnabled: Bool { configuration.useStableChatDock && !configuration.showModel }
    private func animation(_ role: KelvinInteractionMotion) -> Animation? {
      role.animation(reduced: reducedMotion)
    }
    private var motion: Animation? {
      guard !reducedMotion else { return nil }
      // Older hosts may customize the morph spring. Validate their input and
      // use the common presentation curve for the defaults.
      let response = configuration.response
      let damping = configuration.damping
      guard response.isFinite, damping.isFinite, response != 0.38 || damping != 0.90 else {
        return animation(.presentation)
      }
      return KelvinInteractionMotion.Timing.spring(response: max(0.1, response),
        damping: min(1, max(0.1, damping)), blend: 0.10).animation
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
    private var remaining: Int {
      max(0, max(0, configuration.importLimits.maxCount) - attachments.count)
    }
    private var readableBytes: Int {
      configuration.importLimits.bytesAvailable(after: attachments.lazy.map { $0.data.count },
                                                 absoluteLimit: ComposerFileRead.absoluteItemLimit)
    }
    private var allowsLocalActions: Bool {
      !configuration.hasProtectedAttachment && !configuration.secureEntry && attachments.isEmpty
    }
    private var menuAvailable: Bool {
      configuration.showCamera || configuration.showPhotos || configuration.showFiles
        || configuration.showPlugins || configuration.showPassword || !configuration.extraActions.isEmpty
        || (allowsLocalActions && (configuration.onDocuments != nil || configuration.onNewTaskDraft != nil))
    }
    var body: some View {
      lifecycleSurface
    }
    // Separate opaque view types keep the compiler from solving the entire
    // layout, presentation modifiers and lifecycle callbacks in one expression.
    private var morphSurface: some View {
      ComposerMorph(
        width: Double(availableWidth), expansion: expanded ? 1 : 0, textHeight: Double(textHeight),
        attachmentHeight: attachmentHeight, sendVisibility: hasSubmission || isGenerating ? 1 : 0,
        showMicrophone: configuration.showMicrophone, recordingVisibility: recorder.active ? 1 : 0
      ) { g, progress, sendProgress in
        morphLayers(g, progress: progress, sendProgress: sendProgress)
      }
    }
    private func morphLayers(_ g: ComposerGeometry, progress: Double, sendProgress: Double) -> some View {
      ZStack(alignment: .topLeading) {
        baseLayer(g, progress: progress, sendProgress: sendProgress)
        if local {
          if reducedTransparency {
            RoundedRectangle(cornerRadius: CGFloat(g.radius))
              .fill(Color(uiColor: .secondarySystemBackground))
              .padding(.horizontal, CGFloat(g.inset))
              .allowsHitTesting(false)
          } else { localBackdrop(g) }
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
        .opacity(0.8)
        .frame(width: width, height: CGFloat(g.height))
        .position(x: availableWidth / 2, y: CGFloat(g.height / 2))
        .allowsHitTesting(false)
    }
    private func positionedModel(_ g: ComposerGeometry) -> some View {
      let width: CGFloat = max(1, availableWidth - 48)
      let y: CGFloat = max(46, CGFloat(g.height) - 43)
      let transition: AnyTransition = reducedMotion ? .identity : .scale(scale: 0.92, anchor: .bottom).combined(with: .opacity)
      return modelSelector.frame(width: width)
        .position(x: availableWidth / 2, y: y)
        .transition(transition)
    }
    private func positionedAttachments(_ g: ComposerGeometry) -> some View {
      let width: CGFloat = max(1, availableWidth - 32)
      let y: CGFloat = max(48, CGFloat(g.height) - 51)
      let transition: AnyTransition = reducedMotion ? .identity : .scale(scale: 0.95, anchor: .bottom).combined(with: .opacity)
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
      let transition: AnyTransition = reducedMotion ? .identity : .scale(scale: 0.94, anchor: .bottomLeading).combined(with: .opacity)
      return ComposerMenu(actions: portal.menuActions, glass: portal.useGlass, width: w, activate: portal.activate)
        .accessibilityAction(.escape) { portal.dismiss() }
        .position(x: x, y: y)
        .transition(transition)
        .zIndex(10)
    }
    private var stableExpanded: Bool { expanded || configuration.hasProtectedAttachment || configuration.secureEntry }
    // The landscape keyboard can leave less than two rows of usable height.
    // Change insets on the existing editor instead of swapping its view tree.
    private var stableSurface: some View {
      let layout = ComposerDockLayout(width: availableWidth, compactHeight: verticalSize == .compact,
        expanded: stableExpanded, secure: configuration.secureEntry, menu: menuAvailable,
        microphone: configuration.showMicrophone && voiceAllowed, limit: configuration.maxTextHeight,
        measuredHeight: textHeight, lineHeight: emptyLineHeight, empty: text.isEmpty && !markedInput, thumbnail: thumb)
      return VStack(spacing: 4) {
        if !attachments.isEmpty {
          thumbnails(size: layout.stripSize, removable: !configuration.inputLocked).frame(height: layout.stripSize)
        }
        // Keep controls below the focused editor in portrait and inline in landscape.
        ZStack(alignment: .topLeading) {
          NativeText(text: $text, focused: $focused, height: $textHeight,
                     placeholder: configuration.placeholder, expansion: 1,
                     maxHeight: layout.editorLimit,
                     privateInput: editorPrivate, secureEntry: configuration.secureEntry,
                     centeredSingleLine: !stableExpanded, singleLine: configuration.secureEntry, locked: editorLocked,
                     markedInput: $markedInput, onSubmitShortcut: submitFromKeyboard)
            .id(inputIdentity)
            .frame(height: layout.editorHeight)
            .padding(.leading, layout.leading)
            .padding(.trailing, layout.trailing)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transaction { $0.animation = nil }
          stableControls
        }
        .frame(height: layout.height)
      }
      .padding(4)
      .background { Color.clear.modifier(ComposerGlass(radius: 27, enabled: configuration.useLiquidGlass)) }
      .padding(.horizontal, 12)
      .padding(.vertical, 4)
      // No parent drag/tap recognizers over UITextView: UIKit owns selection and keyboard gestures.
      .sheet(isPresented: $attachmentSheet, onDismiss: {
        let action = pendingSheetAction
        pendingSheetAction = nil; sheetActions = []
        defer { restoreSheetFocus = false }
        guard attached, scenePhase == .active, !configuration.inputLocked, !isGenerating else { return }
        if let action, let current = menuItems().first(where: { $0.id == action }) {
          if restoreSheetFocus && (action == "documents" || action == "newDraft" || action == "password") { focused = true }
          current.run()
        } else if restoreSheetFocus { focused = true }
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
                  guard attachmentSheet, pendingSheetAction == nil,
                        sheetActions.contains(where: { $0.instance == item.instance }) else { return }
                  pendingSheetAction = item.id
                  attachmentSheet = false
                } label: {
                  HStack(spacing: 14) {
                    Image(systemName: item.icon).font(.title3).frame(width: 32)
                    Text(verbatim: item.title).font(.body)
                      .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                      .accessibilityHidden(true)
                  }.padding(.horizontal, 20).padding(.vertical, 8).frame(minHeight: 56).contentShape(Rectangle())
                }.buttonStyle(KelvinPressStyle(scales: false)).accessibilityLabel(item.title)
                  .accessibilityIdentifier("kelvin.composer.menu." + item.id)
                if item.id != sheetActions.last?.id { Divider().padding(.leading, 66) }
              }
            }.padding(.vertical, 8)
          }.navigationTitle(configuration.attachmentTitle).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(configuration.closeTitle) { attachmentSheet = false }.accessibilityIdentifier("kelvin.composer.menu.close") } }
        }.presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.medium, .large])
          .presentationDragIndicator(.visible)
    }
    private var stableControls: some View {
      let enabled = primaryEnabled
      return HStack(alignment: .center, spacing: 4) {
          if menuAvailable {
            if importing {
              Button {
                cancelImports()
                softImpact(0.4)
              } label: {
                ZStack {
                  ProgressView().controlSize(.regular)
                  Image(systemName: "stop.fill").font(.system(size: 7))
                }.frame(width: 44, height: 44).contentShape(Rectangle())
              }.buttonStyle(KelvinPressStyle()).accessibilityLabel(configuration.localize("Cancel") + ", " + configuration.attachmentTitle)
                .accessibilityIdentifier("kelvin.composer.cancelImport")
            } else if configuration.compactAttachmentMenu && hosted {
              Button { toggleMenu() } label: {
                Image(systemName: "plus").font(.system(size: 24, weight: .medium)).foregroundStyle(Color.primary)
                  .frame(width: 44, height: 44).contentShape(Rectangle())
              }.buttonStyle(KelvinPressStyle()).accessibilityLabel(configuration.attachmentTitle)
                .accessibilityIdentifier("kelvin.composer.attach")
                .anchorPreference(key: PlusAnchor.self, value: .bounds) { $0 }
                .disabled(configuration.inputLocked || markedInput || attachmentActivity || isGenerating)
            } else if configuration.inlineAttachmentMenu {
              Menu {
                ForEach(menuItems()) { item in Button(action: item.run) { Label(item.title, systemImage: item.icon) } }
              } label: { Image(systemName: "plus").font(.system(size: 24, weight: .medium)).foregroundStyle(Color.primary).frame(width: 44, height: 44).contentShape(Rectangle()) }
              .accessibilityLabel(configuration.attachmentTitle).disabled(configuration.inputLocked || markedInput || attachmentActivity || isGenerating)
            } else {
              action("plus", title: configuration.attachmentTitle) { toggleMenu() }
                .frame(width: 44, height: 44).disabled(configuration.inputLocked || markedInput || attachmentActivity || isGenerating)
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
              .accessibilityIdentifier("kelvin.composer.dictate")
              .disabled(configuration.inputLocked || markedInput || attachmentActivity || dictation.pending || recorder.pending)
          }
          if !configuration.showMicrophone || !voiceAllowed || markedInput || hasSubmission || isGenerating {
          Button(action: submitOrStop) {
            Image(systemName: isGenerating ? "stop.fill" : configuration.sendSymbol)
              .font(.system(size: 18, weight: .semibold))
              .foregroundStyle(configuration.sendForeground)
              .frame(width: 34, height: 34)
              .background(configuration.accent, in: Circle())
              .opacity(enabled ? 1 : 0.30)
              .frame(width: 44, height: 44)
              .contentShape(Rectangle())
          }.buttonStyle(KelvinPressStyle(dimsDisabled: false))
            .id(isGenerating)
            .accessibilityIdentifier(isGenerating ? "kelvin.composer.stop" : "kelvin.composer.send")
            .accessibilityLabel(isGenerating ? configuration.stopTitle : configuration.sendTitle)
            .accessibilityHint(Text(verbatim: isGenerating || enabled ? "" : configuration.submissionHint ?? ""))
            .disabled(!enabled)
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
          dictationPanel.transition(reducedMotion ? .identity : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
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
      .animation(stableDockEnabled ? nil : motion, value: expanded)
      .animation(stableDockEnabled ? nil : animation(.resize), value: textHeight)
      .animation(stableDockEnabled ? nil : animation(.feedback), value: hasSubmission)
      .animation(stableDockEnabled ? nil : animation(.status), value: isGenerating)
      .animation(animation(.disclosure), value: recorder.active)
      .animation(animation(voicePanelVisible ? .presentation : .dismissal), value: voicePanelVisible)
      .animation(animation(.disclosure), value: revealDictation)
    }
    private var photoPickerSurface: some View {
      let request = pickerSession.id
      let selection = Binding<[PhotosPickerItem]>(get: { photos }, set: { items in
        guard !items.isEmpty, pickerSession.consume(.photos, id: request) else { return }
        photos = items
      })
      return animatedSurface
      .photosPicker(
        isPresented: $photoPicker, selection: selection, maxSelectionCount: max(1, remaining),
        matching: .images
      )
      .onChange(of: attachmentActivity) { _, active in
        configuration.onAttachmentActivityChanged?(active)
      }
      .onChange(of: blocksPickerFocus) { _, covered in
        // The first accepted file selects the caption. Avoid opening the
        // keyboard on the previous chat during a slow first download.
        if !covered { restoreFocusAfterPicker() }
      }
      .onChange(of: photos) { _, items in if !items.isEmpty { importPhotos(items) } }
    }
    private var filePickerSurface: some View {
      let request = pickerSession.id
      return photoPickerSurface
      .fileImporter(
        isPresented: $filePicker, allowedContentTypes: [.item], allowsMultipleSelection: true,
        onCompletion: { result in
          guard pickerSession.consume(.files, id: request) else { return }
          importFiles(result)
        },
        onCancellation: { _ = pickerSession.consume(.files, id: request) }
      )
    }
    private var pickerSurface: some View {
      // Retain the presentation ID until onDismiss. consume() changes the
      // picker session ID as soon as the first completion is accepted.
      let request = cameraRequest?.id
      let finish: (Data?) -> Void = { data in
        guard let request, cameraPicker, cameraRequest?.id == request,
              pickerSession.consume(.camera, id: request) else { return }
        cameraRequest?.end(id: request)
        cameraPicker = false
        if let data, cameraAllowed, cameraRequest?.context == editorIdentity { importCamera(data) }
      }
      let dismissed: () -> Void = {
        guard let request, cameraRequest?.id == request else { return }
        if cameraPicker { finish(nil) }
        cameraRequest?.didDismiss(id: request)
      }
      return filePickerSurface
      .sheet(isPresented: Binding(get: { cameraPicker && configuration.compactCamera },
                                  set: { if !$0 { finish(nil) } }), onDismiss: dismissed) {
        ComposerCompactCamera(completion: finish)
          .presentationDetents([.fraction(0.60)]).presentationDragIndicator(.hidden).presentationCornerRadius(30)
      }
      .fullScreenCover(isPresented: Binding(get: { cameraPicker && !configuration.compactCamera },
                                            set: { if !$0 { finish(nil) } }), onDismiss: dismissed) {
        ComposerCamera(completion: finish).ignoresSafeArea()
      }
      .onChange(of: cameraRequest) { _, _ in advanceCamera() }
      .onChange(of: cameraAllowed) { _, allowed in if !allowed { cancelCamera() } }
      .onChange(of: error) { _, value in
        if value == nil { advanceCamera(); restoreFocusAfterPicker() }
      }
    }
    private func restoreFocusAfterPicker() {
      if pickerReturn.consume(in: editorIdentity, allowed: attached && !isGenerating && !configuration.inputLocked,
                              active: scenePhase == .active, covered: blocksPickerFocus || attachmentSheet || error != nil) {
        focused = true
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
    private var removalSurface: some View {
      alertSurface
      .confirmationDialog(configuration.localize("Discard changes?"), isPresented: Binding(
        get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
      ), titleVisibility: .visible, presenting: pendingRemoval) { id in
        Button(configuration.localize("Remove"), role: .destructive) {
          pendingRemoval = nil
          guard attachments.count == 1 else { return }
          removeAttachment(id)
        }
        Button(configuration.localize("Cancel"), role: .cancel) { pendingRemoval = nil }
      }
    }
    private var focusLifecycleSurface: some View {
      removalSurface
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
        if activation.hasPendingSend { activation = ComposerActivationGate() }
        if portal.panel == .menu || (count == 0 && portal.panel == .attachments) { portal.dismiss() }
      }
      .onChange(of: reducedMotion) { _, _ in
        portal.animation = animation(.dismissal)
      }
      .onChange(of: models) { _, items in
        if portal.panel == .model { portal.dismiss() }
        if !items.indices.contains(model) {
          model = max(0, min(model, items.count - 1))
          portal.dismiss()
        }
      }
    }
    private var dictationLifecycleSurface: some View {
      focusLifecycleSurface
      .onChange(of: editorIdentity) { _, _ in
        markedInput = false
        resetTransientInput()
      }
      .onChange(of: content.buffer) { _, _ in
        markedInput = false
        pendingRemoval = nil
        actionGeneration = UUID()
        activation = ComposerActivationGate()
        resetVoiceInput()
      }
      .onChange(of: pendingDictationSend) { _, send in
        if send {
          pendingDictationSend = false
          let matches = pendingDictationContext == inputIdentity
          pendingDictationContext = nil
          if matches && scenePhase == .active && !isGenerating && voiceAllowed && configuration.showMicrophone {
            if ready { submitOrStop() }
            else if focusBeforeVoice && !configuration.inputLocked { focused = true }
          }
        }
      }
      .onChange(of: configuration.inputLocked) { _, locked in
        if locked { resetTransientInput() }
      }
    }
    private var voiceAvailabilitySurface: some View {
      dictationLifecycleSurface
      .onChange(of: voiceAllowed) { _, allowed in
        if !allowed { resetVoiceInput() }
      }
      .onChange(of: configuration.showMicrophone) { _, visible in
        if !visible { resetVoiceInput() }
      }
      .onChange(of: isGenerating) { _, generating in
        if generating { resetTransientInput() }
        else { activation = ComposerActivationGate() }
      }
      .onChange(of: dictation.active) { _, active in
        if active { focused = false }
        configuration.onDictationActivity(active, 0)
      }
      .onChange(of: dictation.levels) { _, levels in
        guard dictation.active else { return }
        configuration.onDictationActivity(true, min(1, max(0, Double(levels.last ?? 0))))
      }
      .onDisappear { configuration.onDictationActivity(false, 0) }
      .onChange(of: text) { _, new in
        if activation.hasPendingSend { activation = ComposerActivationGate() }
        if (dictation.active || dictation.pending) && new != dictation.draft.original {
          resetVoiceInput()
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
        recorder.onError = { _ in }
        // A full-screen system picker may temporarily cover this host. Lock,
        // context and background changes invalidate its request separately.
        guard !cameraPicker, !filePicker, !photoPicker else { return }
        attached = false
        if attachmentActivity { configuration.onAttachmentActivityChanged?(false) }
        resetTransientInput()
      }
      .onChange(of: scenePhase) { _, phase in
        if phase != .active && configuration.compactAttachmentMenu && portal.panel == .menu {
          // Avoid an outgoing menu or a retained action in the app switcher.
          portal.animation = nil
          portal.dismiss()
        } else if phase != .active { portal.dismiss() }
        if phase == .background { resetTransientInput() }
        else if phase == .active { advanceCamera(); restoreFocusAfterPicker() }
      }
    }
    private func resetTransientInput() {
      actionGeneration = UUID()
      cancelImports()
      activation = ComposerActivationGate()
      cancelCamera()
      pickerSession.invalidate()
      pickerReturn.cancel(); restoreSheetFocus = false
      photos = []; photoPicker = false; filePicker = false
      pendingSheetAction = nil; attachmentSheet = false; sheetActions = []
      pendingRemoval = nil
      resetVoiceInput()
      error = nil
      portal.dismiss()
    }
    private func resetVoiceInput() {
      activeDictationContext = nil; pendingDictationContext = nil
      pendingDictationSend = false; revealDictation = false
      if dictation.active || dictation.pending || dictation.finishing { dictation.cancel() }
      if recorder.active || recorder.pending { recorder.cancel() }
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
          maxHeight: min(240, max(32, configuration.maxTextHeight)), privateInput: editorPrivate,
          secureEntry: configuration.secureEntry, singleLine: configuration.secureEntry,
          locked: editorLocked, markedInput: $markedInput, onSubmitShortcut: submitFromKeyboard).id(inputIdentity), g.text,
        transitionPart: .text
      ).opacity(recorder.active ? 0 : 1)
      placed(
        action("plus", title: configuration.attachmentTitle) { toggleMenu() }.anchorPreference(
          key: PlusAnchor.self, value: .bounds
        ) { $0 }, g.plus
      ).opacity(menuAvailable && !recorder.active ? 1 : 0).disabled(
        !menuAvailable || recorder.pending || configuration.inputLocked || markedInput || attachmentActivity || isGenerating)
      placed(modelControl, g.model
      ).opacity(
        configuration.showModel && !models.isEmpty && !recorder.active
          ? ComposerMotion.phase(progress, from: 0.52, to: 0.96) : 0
      ).allowsHitTesting(expanded && configuration.showModel && !models.isEmpty && !configuration.inputLocked)
        .accessibilityHidden(!expanded || !configuration.showModel || models.isEmpty)
      placed(action(configuration.microphoneSymbol, title: configuration.voiceTitle) { beginVoice() }, g.mic).opacity(
        configuration.showMicrophone && voiceAllowed && !recorder.active ? 1 : 0
      ).disabled(!configuration.showMicrophone || !voiceAllowed || recorder.pending || configuration.inputLocked || markedInput || importing || isGenerating)
      placed(
        Button(action: submitOrStop) {
          Image(systemName: isGenerating ? "stop.fill" : configuration.sendSymbol).font(
            .system(size: 18, weight: .semibold)
          ).foregroundStyle(configuration.sendForeground).frame(width: 32, height: 32).background(
            configuration.accent, in: Circle()
          ).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(KelvinPressStyle()).accessibilityLabel(
          isGenerating ? configuration.stopTitle : configuration.sendTitle), g.send
      ).opacity(recorder.active ? 0 : sendProgress).allowsHitTesting(hasSubmission || isGenerating)
        .accessibilityHidden(!hasSubmission && !isGenerating)
        .accessibilityHint(Text(verbatim: isGenerating || ready ? "" : configuration.submissionHint ?? ""))
        .disabled(!primaryEnabled)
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
            Button {
              guard models.indices.contains(entry.offset), models[entry.offset] == entry.element,
                    currentModel != entry.offset, !configuration.inputLocked else { return }
              model = entry.offset
              selectionChanged()
            } label: {
              if entry.offset == currentModel { Label(entry.element, systemImage: "checkmark") }
              else { Text(entry.element) }
            }
          }
        } label: { modelLabel }.buttonStyle(.plain).disabled(configuration.inputLocked)
      } else {
        Button { toggle(.model) } label: { modelLabel }.buttonStyle(KelvinPressStyle()).disabled(configuration.inputLocked)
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
      }.buttonStyle(KelvinPressStyle()).accessibilityLabel(title)
    }
    private func toggle(_ panel: ComposerPanel) {
      guard !configuration.inputLocked else { return }
      portal.animation = animation(.dismissal)
      if portal.panel == panel { portal.dismiss() }
      else { portal.present(panel, using: motion) }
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
              guard !attachmentActivity else { return }
              pickerReturn.record(editorIdentity, wasFocused: focused || restoreSheetFocus)
              guard readableBytes > 0 else {
                error = "Attachment limit reached"
                return
              }
              focused = false
              pickerSession.begin(.photos)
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
              guard !attachmentActivity else { return }
              pickerReturn.record(editorIdentity, wasFocused: focused || restoreSheetFocus)
              guard readableBytes > 0 else {
                error = "Attachment limit reached"
                return
              }
              focused = false
              pickerSession.begin(.files)
              filePicker = true
            }))
      }
      if configuration.showPassword {
        items.append(.init(id: "password", icon: "key.horizontal.fill", title: configuration.passwordTitle, run: { portal.dismiss(); onPassword() }))
      }
      if allowsLocalActions, let open = configuration.onDocuments {
        items.append(.init(id: "documents", icon: "doc.text", title: configuration.localize("Kelvin Documents"),
                           run: { portal.dismiss(); open() }))
      }
      if allowsLocalActions, let create = configuration.onNewTaskDraft {
        items.append(.init(id: "newDraft", icon: "square.and.pencil", title: configuration.localize("New task draft"),
                           run: { portal.dismiss(); create() }))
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
      // A native Menu can retain the original closures past a context change.
      // The custom portal and sheet also verify their own presentation IDs.
      let generation = actionGeneration
      return items.map { item in
        ComposerMenuAction(id: item.id, icon: item.icon, title: item.title, run: {
          guard generation == actionGeneration, attached, scenePhase == .active,
                !configuration.inputLocked, !markedInput, !isGenerating, !attachmentActivity else { return }
          item.run()
        })
      }
    }
    private func toggleMenu() {
      if portal.panel == .menu { portal.dismiss(); return }
      guard !configuration.inputLocked, !isGenerating, !importing, scenePhase == .active else { return }
      guard attached, !markedInput, !attachmentSheet, pendingSheetAction == nil, pendingRemoval == nil, !attachmentActivity else { return }
      let items = menuItems()
      guard !items.isEmpty else { return }
      softImpact(0.4)
      if stableDockEnabled && (verticalSize == .compact || dynamicTypeSize.isAccessibilitySize || !(configuration.compactAttachmentMenu && hosted)) {
        pendingSheetAction = nil; sheetActions = items
        restoreSheetFocus = focused
        focused = false; attachmentSheet = true
        return
      }
      portal.menuActions = items
      portal.compactMenu = configuration.compactAttachmentMenu && stableDockEnabled && hosted
      portal.useGlass = configuration.useLiquidGlass
      toggle(.menu)
    }
    private func submitFromKeyboard() {
      // A repeated shortcut must never cancel the response it just started.
      guard !isGenerating else { return }
      submitOrStop()
    }
    private func submitOrStop() {
      guard attached, scenePhase == .active else { return }
      if isGenerating {
        guard primaryEnabled, activation.accept(.stop, now: ProcessInfo.processInfo.systemUptime) else { return }
        softImpact()
        onStop()
        return
      }
      guard let payload = validatedSubmission else { return }
      guard activation.accept(.send, now: ProcessInfo.processInfo.systemUptime) else { return }
      if pickerSession.source == .photos { pickerSession.invalidate() }
      softImpact(0.65)
      portal.dismiss()
      onSend(payload)
      withAnimation(stableDockEnabled ? nil : animation(.removal)) {
        if configuration.clearOnSend {
          text = ""
          attachments = []
        }
        if configuration.dismissKeyboardOnSend { focused = false }
      }
    }
    private var cameraAllowed: Bool {
      attached && configuration.builtInCamera && configuration.showCamera && !configuration.inputLocked &&
        !configuration.hasProtectedAttachment && !configuration.secureEntry &&
        !isGenerating && !voicePanelVisible && !photoPicker && !filePicker
    }
    private func cancelCamera() {
      cameraPermissionTask?.cancel()
      cameraPermissionTask = nil
      cameraPermissionGeneration = UUID()
      if pickerSession.source == .camera { pickerSession.invalidate() }
      cameraPicker = false
      cameraRequest = nil
    }
    private func advanceCamera() {
      guard var request = cameraRequest else { return }
      let effect = request.advance(context: editorIdentity, allowed: cameraAllowed,
                                   active: scenePhase == .active,
                                   obstructed: error != nil || attachmentSheet || portal.panel != .none)
      switch effect {
      case .wait: return
      case .discard: cancelCamera()
      case .refocus:
        pickerReturn.record(editorIdentity, wasFocused: true)
        cancelCamera()
        restoreFocusAfterPicker()
      case .alert(let message):
        error = message
        cameraRequest = request
      case .present:
        cameraRequest = request
        cameraPicker = true
      }
    }
    private func openCamera() {
      guard configuration.builtInCamera else {
        onCamera()
        return
      }
      guard cameraAllowed, cameraRequest == nil, !importing else { return }
      pickerSession.begin(.camera)
      let token = pickerSession.id
      cameraPermissionGeneration = token
      cameraRequest = ComposerCameraRequest(id: token, context: editorIdentity,
                                            restoreFocus: focused || restoreSheetFocus)
      guard readableBytes > 0 else {
        cameraRequest?.resolve(id: token, failure: "Attachment limit reached")
        return
      }
      guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
        cameraRequest?.resolve(id: token, failure: "Camera unavailable")
        return
      }
      guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else {
        cameraRequest?.resolve(id: token, failure: "Camera permission is not configured.")
        return
      }
      cameraPermissionTask = Task { @MainActor in
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        guard cameraPermissionGeneration == token, attached, !Task.isCancelled else { return }
        cameraPermissionTask = nil
        cameraRequest?.resolve(id: token, failure: granted ? nil : "Camera access denied")
      }
    }
    private func selectionChanged() {
      guard configuration.haptics, scenePhase == .active else { return }
      if let feedback = configuration.onSelectionChanged { feedback(); return }
      UISelectionFeedbackGenerator().selectionChanged()
    }
    private func softImpact(_ intensity: CGFloat = 0.5) {
      guard configuration.haptics, scenePhase == .active else { return }
      if let feedback = configuration.onSoftImpact { feedback(); return }
      UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: intensity)
    }
    private func beginVoice() {
      guard attached, scenePhase == .active, !configuration.inputLocked, !markedInput, configuration.showMicrophone, voiceAllowed, !isGenerating, !attachmentActivity, !dictation.active, !dictation.pending, !recorder.active, !recorder.pending else { return }
      portal.dismiss()
      focusBeforeVoice = focused
      if configuration.builtInRecording && !configuration.privateInput {
        softImpact(); recorder.start(); return
      }
      guard configuration.builtInDictation else { softImpact(); onVoice(); return }
      softImpact(0.4)
      focused = false
      revealDictation = !text.isEmpty
      let request = inputIdentity
      activeDictationContext = request
      dictation.start(original: text, locale: configuration.dictationLocale,
        allowsNetwork: configuration.allowsNetworkDictation && !configuration.privateInput, haptics: configuration.haptics,
        onFinish: { value, send in
          guard activeDictationContext == request else { return }
          activeDictationContext = nil
          withAnimation(animation(.dismissal)) { text = value; revealDictation = false }
          if send { pendingDictationContext = request; pendingDictationSend = true }
          else if focusBeforeVoice && scenePhase == .active { focused = true }
        }, onError: { message in
          guard activeDictationContext == request else { return }
          activeDictationContext = nil
          error = message
          if focusBeforeVoice && scenePhase == .active { focused = true }
        })
    }
    private func cancelDictation() {
      softImpact()
      activeDictationContext = nil
      dictation.cancel()
      pendingDictationSend = false
      revealDictation = false
      if focusBeforeVoice && scenePhase == .active { focused = true }
    }
    private var dictationPanel: some View {
      VStack(spacing: 0) {
        if !attachments.isEmpty {
          thumbnails(size: min(thumb, 76), removable: false).frame(height: min(thumb, 76))
            .padding(8).allowsHitTesting(false)
        }
        if revealDictation {
          ComposerTranscript(draft: dictation.draft, title: configuration.dictationTitle,
            accent: configuration.foregroundAccent, width: availableWidth - (stableDockEnabled ? 64 : 80),
            maximum: min(verticalSize == .compact ? 110 : .greatestFiniteMagnitude, configuration.dictationPreviewMaxHeight),
            size: dynamicTypeSize).equatable()
        }
        HStack(spacing: 2) {
          Button(action: cancelDictation) {
            Image(systemName: "xmark").font(.system(size: 17, weight: .medium))
              .foregroundStyle(.primary).frame(width: 32, height: 32)
              .background(.primary.opacity(0.07), in: Circle()).frame(width: 44, height: 44)
          }.buttonStyle(KelvinPressStyle()).accessibilityLabel(configuration.closeTitle)
          Text(voiceDuration(dictation.elapsed)).font(.caption.monospacedDigit())
            .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.65)
            .frame(maxWidth: 82)
          Button {
            softImpact(0.4)
            withAnimation(animation(.disclosure)) { revealDictation.toggle() }
          } label: {
            Group {
              if dictation.pending { ProgressView().controlSize(.small) }
              else { ComposerWave(levels: dictation.levels).foregroundStyle(configuration.foregroundAccent) }
            }.frame(minWidth: 44, maxWidth: .infinity).frame(height: 44).contentShape(Rectangle())
          }.buttonStyle(KelvinPressStyle()).disabled(dictation.pending)
            .accessibilityLabel(revealDictation ? configuration.dictationHideTitle : configuration.dictationRevealTitle)
          Button {
            softImpact(0.55); dictation.finish(send: false)
          } label: {
            Group {
              if dictation.finishing { ProgressView().controlSize(.small) }
              else { Image(systemName: "stop.fill").font(.system(size: 14, weight: .semibold)) }
            }.frame(width: 32, height: 32).background(.primary.opacity(0.07), in: Circle())
              .frame(width: 44, height: 44)
          }.buttonStyle(KelvinPressStyle()).disabled(dictation.finishing || dictation.pending).accessibilityLabel(configuration.dictationFinishTitle)
          Button {
            // submitOrStop owns the accepted-send feedback.
            dictation.finish(send: true)
          } label: {
            Image(systemName: "arrow.up").font(.system(size: 18, weight: .semibold))
              .foregroundStyle(configuration.sendForeground).frame(width: 32, height: 32)
              .background(configuration.accent, in: Circle()).frame(width: 44, height: 44)
          }.buttonStyle(KelvinPressStyle()).disabled(dictation.finishing || dictation.pending || isGenerating || importing)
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
        }.buttonStyle(KelvinPressStyle()).accessibilityLabel(configuration.closeTitle)
        Text(voiceDuration(recorder.elapsed)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        ComposerWave(levels: recorder.levels).foregroundStyle(configuration.foregroundAccent)
        if !recorder.stopped {
          Button {
            recorder.stopCapture()
          } label: {
            Image(systemName: "stop.fill").font(.system(size: 14)).frame(width: 32, height: 32)
              .background(.primary.opacity(0.08), in: Circle()).frame(width: 44, height: 44)
          }.buttonStyle(KelvinPressStyle()).accessibilityLabel(configuration.stopTitle)
        }
        Button {
          if let url = recorder.finish() { onVoiceRecording(url) }
          focused = focusBeforeVoice
        } label: {
          Image(systemName: "arrow.up").font(.system(size: 18, weight: .semibold)).foregroundStyle(
            configuration.sendForeground
          ).frame(width: 32, height: 32).background(configuration.accent, in: Circle()).frame(
            width: 44, height: 44)
        }.buttonStyle(KelvinPressStyle()).accessibilityLabel(configuration.sendTitle)
      }
    }
    private func attachmentPreview(_ item: ComposerAttachment, size: CGFloat) -> some View {
      let document = stableDockEnabled && item.preview == nil
      return Group {
        if let image = item.preview {
          if stableDockEnabled { Image(uiImage: image).resizable().scaledToFit() }
          else { Image(uiImage: image).resizable().scaledToFill() }
        } else if document {
          HStack(spacing: 8) {
            Image(systemName: "doc").font(.body).foregroundStyle(.secondary)
            Text(verbatim: item.name).font(.caption)
              .lineLimit(dynamicTypeSize.isAccessibilitySize ? 1 : 2).truncationMode(.middle)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .padding(.leading, 10).padding(.trailing, 44)
        } else {
          VStack(spacing: 6) {
            Image(systemName: "doc").font(.title2)
            Text(item.name).font(.caption2).lineLimit(2).truncationMode(.middle)
          }
        }
      }
      .frame(width: document ? min(250, max(178, availableWidth - 76)) : size, height: size)
      .clipped().background(surface).privacySensitive()
      .clipShape(RoundedRectangle(cornerRadius: min(18, size / 6)))
      .accessibilityElement(children: .ignore).accessibilityLabel(item.name)
      .composerTransitionFrame(.attachment(item.id), enabled: configuration.reportsTransitionFrames && size == thumb && portal.panel == .none)
    }
    private var canRemoveAttachment: Bool {
      attached && scenePhase == .active && !configuration.inputLocked && !markedInput &&
        !isGenerating && !voicePanelVisible && !attachmentActivity
    }
    private func removeAttachment(_ id: UUID) {
      guard canRemoveAttachment, attachments.contains(where: { $0.id == id }) else { return }
      if attachments.count == 1 { focused = false }
      withAnimation(animation(.removal)) { attachments.removeAll { $0.id == id } }
    }
    private func thumbnails(size: CGFloat, removable: Bool) -> some View {
      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(attachments) { item in
              ZStack(alignment: .topTrailing) {
                if stableDockEnabled || portal.panel == .attachments {
                  attachmentPreview(item, size: size)
                } else {
                  Button { toggle(.attachments) } label: { attachmentPreview(item, size: size) }
                    .buttonStyle(KelvinPressStyle()).accessibilityLabel(item.name)
                }
                if removable {
                  Button {
                    guard canRemoveAttachment else { return }
                    if content.removingDiscardsCaption(fileCount: attachments.count) {
                      pendingRemoval = item.id
                    } else { removeAttachment(item.id) }
                  } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 18)).foregroundStyle(
                      .white, .black.opacity(reducedTransparency ? 1 : 0.65)
                    ).frame(width: 44, height: 44).contentShape(Rectangle())
                  }.buttonStyle(KelvinPressStyle())
                    .accessibilityLabel(configuration.localize("Remove") + " " + item.name)
                    .accessibilityIdentifier("kelvin.composer.removeAttachment")
                    .disabled(!canRemoveAttachment)
                }
              }
              .id(item.id)
            }
          }
        }
        .onChange(of: attachments.count) { old, current in
          if stableDockEnabled, current > old, let id = attachments.last?.id {
            proxy.scrollTo(id, anchor: .trailing)
          }
        }
      }
    }
    private var attachmentPanel: some View {
      VStack(alignment: .leading, spacing: 3) {
        thumbnails(size: 52, removable: !configuration.inputLocked).frame(height: 52)
        action("xmark", title: configuration.closeTitle) { portal.dismiss() }.frame(
          width: 44, height: 44)
      }
    }
    private var modelSelector: some View {
      let generation = portal.generation
      return ComposerModelTrack(
        models: models, prefix: configuration.modelPrefix, label: configuration.localize("Model"),
        selection: Binding(get: { currentModel }, set: { newValue in
          guard portal.generation == generation, portal.panel == .model, models.indices.contains(newValue) else { return }
          model = newValue
        }),
        accent: configuration.accent, ink: configuration.foregroundAccent,
        thumb: configuration.sendForeground, glass: configuration.useLiquidGlass,
        onSelection: selectionChanged, onDone: { portal.dismiss(ifCurrent: generation) }
      ).id(generation)
    }
    private func append(_ data: Data, name: String, token: UUID) async {
      guard attached, !configuration.inputLocked, scenePhase != .background, importGeneration == token else { return }
      guard !data.isEmpty else { importFailure = "File unavailable"; return }
      guard data.count <= readableBytes else { importFailure = "Attachment limit reached"; return }
      // ImageIO decode must not block keyboard layout, camera dismissal or scrolling.
      let worker = Task.detached(priority: .utility) { ComposerAttachment.thumbnailCG(data) }
      let preview = await withTaskCancellationHandler(operation: { await worker.value }, onCancel: { worker.cancel() })
      guard !Task.isCancelled, attached, !configuration.inputLocked, scenePhase != .background,
            importGeneration == token else { return }
      guard data.count <= readableBytes else { importFailure = "Attachment limit reached"; return }
      let item = ComposerAttachment(name: name, data: data, preparedPreview: preview.map { UIImage(cgImage: $0) })
      withAnimation(animation(.insertion)) { attachments.append(item) }
    }
    private func importCamera(_ data: Data) {
      guard attached, !importing, !configuration.inputLocked, scenePhase != .background else { return }
      importing = true
      let token = UUID(); importGeneration = token
      importTask = Task { @MainActor in
        defer { finishImport(token) }
        await append(data, name: "Camera.jpg", token: token)
      }
    }
    private func finishImport(_ token: UUID) {
      guard importGeneration == token else { return }
      importing = false; importTask = nil
      // A partial batch leaves successful files in place. Wait until all
      // outstanding items finish before interrupting the editor with one alert.
      if let failure = importFailure, !Task.isCancelled { error = failure }
      importFailure = nil
    }
    private func cancelImports() {
      importGeneration = UUID(); importTask?.cancel(); importTask = nil; importing = false
      importFailure = nil
    }
    private func importPhotos(_ items: [PhotosPickerItem]) {
      guard attached, !importing, !configuration.inputLocked, scenePhase != .background else { photos = []; return }
      importing = true
      let selected = Array(items.prefix(remaining)), token = UUID()
      importGeneration = token; photos = []
      if items.count > selected.count { importFailure = "Attachment limit reached" }
      importTask = Task { @MainActor in
        defer { finishImport(token) }
        for (i, item) in selected.enumerated() {
          guard !Task.isCancelled, importGeneration == token else { return }
          do {
            guard readableBytes > 0 else { importFailure = "Attachment limit reached"; break }
            let photo = try await item.loadTransferable(type: ComposerImportedPhoto.self)
            guard !Task.isCancelled, importGeneration == token, attached else { return }
            if let photo { await append(photo.data, name: "Photo-\(i+1)", token: token) }
            else { importFailure = "Unable to read photo" }
          } catch {
            if !Task.isCancelled, importGeneration == token, !(error is CancellationError) {
              importFailure = "Unable to read photo"
            }
          }
        }
      }
    }
    private func importFiles(_ result: Result<[URL], Error>) {
      guard attached, !importing, !configuration.inputLocked, scenePhase != .background else { return }
      do {
        let selection = try result.get()
        let urls = Array(selection.prefix(remaining)), token = UUID()
        guard !urls.isEmpty else {
          if !selection.isEmpty { error = "Attachment limit reached" }
          return
        }
        importing = true; importGeneration = token
        if selection.count > urls.count { importFailure = "Attachment limit reached" }
        importTask = Task { @MainActor in
          defer { finishImport(token) }
          for url in urls {
            guard !Task.isCancelled, importGeneration == token else { return }
            do {
              let limit = readableBytes
              guard limit > 0 else { importFailure = "Attachment limit reached"; break }
              let job = Task.detached(priority: .userInitiated) { try ComposerFileRead.read(url, limit: limit) }
              let data = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
              guard !Task.isCancelled, importGeneration == token, attached else { return }
              await append(data, name: url.lastPathComponent, token: token)
            } catch {
              if !Task.isCancelled, importGeneration == token { reportFileFailure(error) }
            }
          }
        }
      } catch { reportFileFailure(error) }
    }
    private func reportFileFailure(_ failure: Error) {
      // File-provider errors can carry a private path, name or account identifier.
      let cause = failure as NSError
      guard !(failure is CancellationError),
            !(cause.domain == NSCocoaErrorDomain && cause.code == NSUserCancelledError) else { return }
      let reason = cause.domain == "NativeComposerKit" && cause.code == 2 ? "Attachment limit reached" : "File unavailable"
      if importing { importFailure = reason } else { error = reason }
    }
  }

  /// Amplitude samples do not invalidate the potentially long transcript layout.
  private struct ComposerTranscript: View, Equatable {
    let draft: ComposerDictationDraft
    let title: String
    let accent: Color
    let width: CGFloat
    let maximum: CGFloat
    let size: DynamicTypeSize
    private var height: CGFloat {
      let font = UIFont.preferredFont(forTextStyle: .body)
      let text = draft.text
      let bounds = ((text.isEmpty ? title : text) as NSString).boundingRect(
        with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil)
      return min(max(40, maximum), max(32, ceil(bounds.height) + 10))
    }
    var body: some View {
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            if draft.text.isEmpty {
              Text(title).foregroundStyle(.secondary)
            } else {
              (Text(draft.stableText).foregroundColor(.secondary) +
               Text(draft.changing).foregroundColor(accent))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Color.clear.frame(height: 1).id("dictationEnd")
          }.font(.body).padding(.horizontal, 16).padding(.top, 8)
        }.onChange(of: draft.hypothesis) { _, _ in proxy.scrollTo("dictationEnd", anchor: .bottom) }
          .onAppear { proxy.scrollTo("dictationEnd", anchor: .bottom) }
      }.frame(height: height)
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
    let models: [String]
    let prefix: String
    let label: String
    @Binding var selection: Int
    let accent: Color
    let ink: Color
    let thumb: Color
    let glass: Bool
    let onSelection: () -> Void
    let onDone: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.layoutDirection) private var direction
    @GestureState private var drag: CGFloat? = nil
    @State private var lastTick: Int?
    @State private var dismissTask: Task<Void, Never>?

    private var preview: Int {
      guard let drag else { return selection }
      return ComposerMotion.snap(Double(drag), count: models.count)
    }

    private func adjust(by amount: Int) {
      dismissTask?.cancel()
      let next = selection + amount
      guard models.indices.contains(next) else { return }
      withAnimation(KelvinInteractionMotion.selection.animation(reduced: reduced)) { selection = next }
      onSelection()
    }

    var body: some View {
      VStack(spacing: 10) {
        HStack(spacing: 4) {
          Text(prefix)
          if models.indices.contains(preview) { Text(models[preview]).foregroundStyle(ink) }
        }.font(.title3.weight(.medium))
        track
      }
      .onDisappear { dismissTask?.cancel() }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(label)
      .accessibilityValue(models.indices.contains(selection) ? models[selection] : "")
      .accessibilityAdjustableAction { direction in
        if direction == .increment { adjust(by: 1) }
        else if direction == .decrement { adjust(by: -1) }
      }
      .accessibilityAction(.default) { onDone() }
      .accessibilityAction(.escape) { onDone() }
    }

    private var track: some View {
      GeometryReader { geo in
        let geometry = ComposerTrackGeometry(width: geo.size.width, rightToLeft: direction == .rightToLeft)
        let snap = models.count > 1 ? CGFloat(selection) / CGFloat(models.count - 1) : 0
        ZStack(alignment: .leading) {
          Capsule().fill(accent)
          HStack {
            ForEach(models.indices, id: \.self) { i in
              Circle().fill(thumb.opacity(0.35)).frame(width: 10, height: 10)
              if i < models.count - 1 { Spacer(minLength: 0) }
            }
          }.padding(.horizontal, 24)
          Circle().fill(thumb).shadow(color: .black.opacity(0.14), radius: 3)
            .frame(width: 40, height: 40)
            .offset(x: geometry.offset(fraction: drag ?? snap))
            .animation(drag == nil ? KelvinInteractionMotion.selection.animation(reduced: reduced) : nil, value: drag == nil)
        }
        .frame(width: max(1, geo.size.width - 20), height: 46)
        .padding(10).contentShape(Rectangle())
        .modifier(ComposerGlass(radius: 34, enabled: glass, interactive: true))
        .gesture(
          DragGesture(minimumDistance: 0)
            .updating($drag) { value, position, transaction in
              // SwiftUI resets GestureState on interruption. The host sees
              // only a completed gesture, never an intermediate preview.
              transaction.animation = nil
              position = geometry.position(at: value.location.x)
            }
            .onChanged { value in
              dismissTask?.cancel()
              let next = ComposerMotion.snap(Double(geometry.position(at: value.location.x)), count: models.count)
              if next != (lastTick ?? selection) { onSelection() }
              lastTick = next
            }
            .onEnded { value in
              let next = ComposerMotion.snap(Double(geometry.position(at: value.location.x)), count: models.count)
              guard models.indices.contains(next) else { return }
              if selection != next { selection = next }
              if reduced { onDone(); return }
              dismissTask = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
                guard !Task.isCancelled else { return }
                onDone()
              }
            })
        .onChange(of: drag == nil) { _, ended in if ended { lastTick = nil } }
      }.frame(height: 66)
    }
  }
#endif
